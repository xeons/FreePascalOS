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
  The Framework laptops' embedded controller (Framework's fork of the
  ChromeOS EC), beside the ACPI embedded controller the firmware's AML
  uses (Io.AcpiEmbeddedController): the battery as the controller sees
  it (health: cycles, design and full capacity), the battery's charge
  limit, the fans' speeds and duty, and the temperature sensors.

  Found only on a Framework machine, and only safely:
  1. SMBIOS must name the system's maker "Framework" (Linux's DMI match);
     elsewhere no port is touched at all;
  2. the memory map must read "EC" at 20h: first at E00h, where the AMD
     models' NPCX controller has it (Linux's REMAP_MEMORY quirk), then at
     the usual 900h. Reading the map writes nothing;
  3. the map must offer host command protocol 3, and HELLO (the first
     write) must come back with its input plus 01020304h.
  Then the version, the charge limit and the sensors' names are asked
  for once, and the memory map (battery, fans, temperatures, lid) is
  read again by PollFrameworkEc (the platform thread, every few seconds).
  The ACPI device the firmware describes it with (FRMWC004, or
  GOOG0004) is only logged. The Intel models' Microchip MEC controller
  is not driven (its EMI window is shared with AML under the ECMT
  mutex): the log says so.

  Commands go one at a time (a mutex), from threads (a command waits up
  to a second); the readings are a snapshot under a spin lock.

  Its functions are sub-nodes of the controller's ACPI node (cros-ec-lpc)
  by the controller's feature flags, as Linux's MFD cells
  (Drivers.ChromeEcCells, Drivers.ChromeEcCellDrivers): the fans and
  temperatures, the charge limit, the keyboard backlight and the USB-C
  ports each answer only while their cell's driver runs. The cros-ec-lpc
  driver stopping releases the controller (no port is touched until it
  starts again: ReleaseFrameworkEc, RetakeFrameworkEc).
  Logged with [ec] and [battery].
}
unit Drivers.FrameworkEc;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.ChromeEcCommands,
  Drivers.ChromeEcCells;

const
  MaximumEcSensorName = 32;
  EcFanAutomatic = $FF;

type
  TEcSensorName = array[0..MaximumEcSensorName - 1] of Char;

  TFrameworkEcState = record
    Present: Boolean;
    Version: TEcVersion;
    HasChargeLimit: Boolean;
    ChargeLimitPercent: LongWord;
    Battery: TEcBattery;
    Sensors: TEcSensors;
    SensorNames: array[0..EcTemperatureEntries + EcTemperatureEntriesB - 1] of TEcSensorName;
    { EcFanAutomatic, or the duty set by hand (percent). }
    FanDuty: LongWord;
    LidKnown: Boolean;
    LidOpen: Boolean;
  end;

{ Looks for the controller (platform thread, after the ACPI namespace);
  AcpiDeviceFound: the firmware describes one (FRMWC004, GOOG0004). }
function StartFrameworkEc(AcpiDeviceFound: Boolean): Boolean;
function FrameworkEcIsPresent: Boolean;
{ Reads the memory map again. }
procedure PollFrameworkEc;
procedure GetFrameworkEcState(out State: TFrameworkEcState);
{ 0 or an Error* code: the battery's charge limit (50-100). }
function SetFrameworkChargeLimit(Percent: LongWord): LongInt;
{ 0 or an Error* code: every fan's duty (0-100), or EcFanAutomatic. }
function SetFrameworkFanDuty(Duty: LongWord): LongInt;
{ A host command for the other Framework drivers (the USB-C ports, the
  keyboard backlight): the controller's result (EcResultSuccess, ...)
  or an EcTransfer* code; EcTransferTimedOut if there is no controller.
  Threads only; one command at a time. }
function SendFrameworkEcCommand(Code: Word; Version: Byte; Parameters: PByte; ParameterLength: LongWord;
  Response: PByte; Capacity: LongWord; out ResponseLength: LongWord): LongInt;

{ The controller was found at start (whether or not its driver runs). }
function FrameworkEcWasFound: Boolean;
{ Its cells, by the features it gave (Drivers.ChromeEcCells). }
function FrameworkEcCells: TEcCells;
{ The cros-ec-lpc driver stops: the running command finishes, then
  nothing touches the controller; RetakeFrameworkEc when it starts
  again (False if there is no controller). }
procedure ReleaseFrameworkEc;
function RetakeFrameworkEc: Boolean;
{ A cell's driver runs (Drivers.ChromeEcCellDrivers); once any cell is
  managed, a function answers only while its cell runs. }
procedure SetEcCellRunning(Cell: TEcCell; Running: Boolean);
function EcCellIsRunning(Cell: TEcCell): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Hal.PortIo,
  Kernel.Clock,
  Kernel.Arch.Cpu,
  Kernel.Scheduler,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Drivers.ChromeEcLpc,
  Debug.Output;

const
  VendorName = 'Framework';
  NameCapacity = 64;
  ChargeLimitLowest = 50;

var
  Ports: TEcPorts;
  CommandLock: TMutex;
  StateLock: TSpinLock;
  State: TFrameworkEcState;
  Present: Boolean = False;
  Found: Boolean = False;
  Features: TEcFeatures;
  FeaturesKnown: Boolean;
  CellsManaged: Boolean = False;
  CellRunning: array[TEcCell] of Boolean;

{ --- Ports ------------------------------------------------------------------------ }

function KernelReadPort(Port: Word): Byte;
begin
  Result := ReadPortByte(Port);
end;

procedure KernelWritePort(Port: Word; Value: Byte);
begin
  WritePortByte(Port, Value);
end;

procedure KernelSleep(Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

procedure KernelStall(Microseconds: LongWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

function KernelNow: QWord;
begin
  Result := UptimeMilliseconds;
end;

{ --- Log ---------------------------------------------------------------------------- }

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('ec');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayCommandFailed(Name: PChar; Code: LongInt);
begin
  DebugBeginMessage;
  DebugWriteTag('ec');
  DebugWrite(Name);
  DebugWrite(' failed: ');
  case Code of
    EcTransferTimedOut: DebugWrite('no answer within a second');
    EcTransferBadResponse: DebugWrite('the response did not check');
    EcTransferTooLong: DebugWrite('the request is too long');
  else
    begin
      DebugWrite(EcResultName(LongWord(Code)));
      DebugWrite(' (');
      DebugWriteDecimal(LongWord(Code));
      DebugWrite(')');
    end;
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Commands ------------------------------------------------------------------------- }

function Command(Code: Word; Version: Byte; Parameters: PByte; ParameterLength: LongWord; Response: PByte;
  Capacity: LongWord; out ResponseLength: LongWord): LongInt;
begin
  AcquireMutex(CommandLock);
  Result := SendEcCommand(Ports, Code, Version, Parameters, ParameterLength, Response, Capacity, ResponseLength);
  ReleaseMutex(CommandLock);
end;

function Hello: Boolean;
var
  Parameters: array[0..3] of Byte;
  Answer: array[0..3] of Byte;
  Length: LongWord;
  Code: LongInt;
begin
  EncodeHello(@Parameters[0]);
  Code := Command(EcCommandHello, 0, @Parameters[0], 4, @Answer[0], SizeOf(Answer), Length);
  if Code <> EcResultSuccess then
  begin
    SayCommandFailed('HELLO', Code);
    Exit(False);
  end;
  Result := HelloAnswerIsRight(@Answer[0], Length);
  if not Result then
    Say('HELLO came back wrong: not driven');
end;

procedure ReadVersion;
var
  Answer: array[0..127] of Byte;
  Length: LongWord;
  Code: LongInt;
begin
  Code := Command(EcCommandGetVersion, 0, nil, 0, @Answer[0], SizeOf(Answer), Length);
  if Code <> EcResultSuccess then
  begin
    SayCommandFailed('GET_VERSION', Code);
    Exit;
  end;
  DecodeVersion(@Answer[0], Length, State.Version);
  DebugBeginMessage;
  DebugWriteTag('ec');
  DebugWrite('firmware: read-only ');
  DebugWrite(@State.Version.ReadOnlyVersion[0]);
  DebugWrite(', read-write ');
  DebugWrite(@State.Version.ReadWriteVersion[0]);
  if State.Version.CurrentImage = 2 then
    DebugWriteLine(' (running read-write)')
  else
    DebugWriteLine(' (running read-only)');
  DebugEndMessage;
end;

function ReadChargeLimit(out Percent: LongWord): Boolean;
var
  Parameters: array[0..2] of Byte;
  Answer: array[0..7] of Byte;
  Length: LongWord;
  Code: LongInt;
  Maximum: Byte;
  Minimum: Byte;
begin
  Percent := 0;
  EncodeChargeLimit(EcChargeLimitGet, 0, 0, @Parameters[0]);
  Code := Command(EcCommandChargeLimitControl, 0, @Parameters[0], 3, @Answer[0], SizeOf(Answer), Length);
  if Code <> EcResultSuccess then
  begin
    SayCommandFailed('charge limit (3E03h)', Code);
    Exit(False);
  end;
  Result := DecodeChargeLimit(@Answer[0], Length, Maximum, Minimum);
  { 0 (or past 100): no limit set. }
  if Result then
  begin
    Percent := Maximum;
    if (Percent = 0) or (Percent > 100) then
      Percent := 100;
  end;
end;

procedure ReadSensorNames(const Sensors: TEcSensors);
var
  Index: Integer;
  Parameter: Byte;
  Answer: array[0..63] of Byte;
  Length: LongWord;
begin
  for Index := 0 to Sensors.TemperatureCount - 1 do
  begin
    if not Sensors.Present[Index] then
      Continue;
    Parameter := Byte(Index);
    if Command(EcCommandTemperatureSensorInfo, 0, @Parameter, 1, @Answer[0], SizeOf(Answer), Length) =
       EcResultSuccess then
      DecodeSensorName(@Answer[0], Length, @State.SensorNames[Index][0], MaximumEcSensorName)
    else
      CopyText(@State.SensorNames[Index][0], 'Sensor', MaximumEcSensorName);
  end;
end;

{ --- Readings ------------------------------------------------------------------------- }

procedure WriteBatteryLine(const Battery: TEcBattery);
begin
  DebugBeginMessage;
  DebugWriteTag('battery');
  DebugWrite('embedded controller: ');
  if not Battery.Present then
  begin
    DebugWriteLine('no battery');
    DebugEndMessage;
    Exit;
  end;
  DebugWrite(@Battery.Maker[0]);
  DebugWrite(' ');
  DebugWrite(@Battery.Model[0]);
  DebugWrite(' (');
  DebugWrite(@Battery.Chemistry[0]);
  DebugWrite('): ');
  DebugWriteDecimal(Battery.RemainingCapacity);
  DebugWrite(' of ');
  DebugWriteDecimal(Battery.LastFullCapacity);
  DebugWrite(' mAh (design ');
  DebugWriteDecimal(Battery.DesignCapacity);
  DebugWrite(' mAh), ');
  DebugWriteDecimal(Battery.Voltage);
  DebugWrite(' mV, ');
  DebugWriteDecimal(Battery.Rate);
  DebugWrite(' mA, ');
  DebugWriteDecimal(Battery.CycleCount);
  DebugWrite(' cycles');
  if Battery.Charging then
    DebugWrite(', charging');
  if Battery.Discharging then
    DebugWrite(', discharging');
  if Battery.AcPresent then
    DebugWrite(', on AC');
  if Battery.Invalid then
    DebugWrite(' (the controller marks the data invalid)');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteSensorLine(const Sensors: TEcSensors);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('ec');
  DebugWriteDecimal(Sensors.FanCount);
  DebugWrite(' fans');
  for Index := 0 to Sensors.FanCount - 1 do
  begin
    DebugWrite(' ');
    DebugWriteDecimal(Sensors.FanRpm[Index]);
    DebugWrite(' rpm');
    if Sensors.FanStalled[Index] then
      DebugWrite(' (stalled)');
  end;
  DebugWrite('; temperatures');
  for Index := 0 to Sensors.TemperatureCount - 1 do
    if Sensors.Present[Index] then
    begin
      DebugWrite(' ');
      DebugWrite(@State.SensorNames[Index][0]);
      DebugWrite('=');
      if Sensors.MilliCelsius[Index] = Low(LongInt) then
        DebugWrite('?')
      else
        DebugWriteSignedDecimal(Sensors.MilliCelsius[Index] div 1000);
    end;
  DebugWriteLine(' C');
  DebugEndMessage;
end;

procedure TakeMemoryMap(const Map: TEcMemoryMap);
var
  Battery: TEcBattery;
  Sensors: TEcSensors;
  LidKnown: Boolean;
  LidOpen: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  DecodeMemoryMapBattery(Map, Battery);
  DecodeMemoryMapSensors(Map, Sensors);
  LidOpen := MemoryMapLidOpen(Map, LidKnown);
  PreviousLevel := AcquireSpinLock(StateLock);
  State.Battery := Battery;
  State.Sensors := Sensors;
  State.LidKnown := LidKnown;
  State.LidOpen := LidOpen;
  ReleaseSpinLock(StateLock, PreviousLevel);
end;

procedure PollFrameworkEc;
var
  Map: TEcMemoryMap;
  Read: Boolean;
begin
  if not Present then
    Exit;
  { Under the command lock: a released controller is not read. }
  AcquireMutex(CommandLock);
  Read := Present;
  if Read then
    ReadWholeEcMemoryMap(Ports, Map);
  ReleaseMutex(CommandLock);
  { A map gone blank (the controller resetting): keep the last reading. }
  if Read and MemoryMapHasSignature(Map) then
    TakeMemoryMap(Map);
end;

{ EC_CMD_GET_FEATURES: two words of EC_FEATURE_* bits. }
procedure ReadFeatures;
var
  Answer: array[0..7] of Byte;
  Length: LongWord;
begin
  ZeroMemory(@Features, SizeOf(Features));
  FeaturesKnown := (Command(EcCommandGetFeatures, 0, nil, 0, @Answer[0], SizeOf(Answer), Length) =
    EcResultSuccess) and (Length >= 8);
  if not FeaturesKnown then
    Exit;
  Features[0] := LongWord(Answer[0]) or (LongWord(Answer[1]) shl 8) or (LongWord(Answer[2]) shl 16) or
    (LongWord(Answer[3]) shl 24);
  Features[1] := LongWord(Answer[4]) or (LongWord(Answer[5]) shl 8) or (LongWord(Answer[6]) shl 16) or
    (LongWord(Answer[7]) shl 24);
end;

{ --- Finding it --------------------------------------------------------------------------- }

function IsFrameworkMachine(Product: PChar; Capacity: Integer): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Vendor: array[0..NameCapacity - 1] of Char;
begin
  Result := False;
  Product[0] := #0;
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Exit;
  if not FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosManufacturerField, @Vendor[0],
    SizeOf(Vendor)) then
    Exit;
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosProductNameField, Product, Capacity);
  Result := TextIsEqual(@Vendor[0], VendorName);
end;

{ The memory map's base: E00h or 900h, whichever reads "EC". }
function FindMemoryMap(out Map: TEcMemoryMap): Boolean;
begin
  Ports.MemoryMapBase := EcPortMemoryMapFramework;
  ReadWholeEcMemoryMap(Ports, Map);
  if MemoryMapHasSignature(Map) then
    Exit(True);
  Ports.MemoryMapBase := EcPortMemoryMapStandard;
  ReadWholeEcMemoryMap(Ports, Map);
  Result := MemoryMapHasSignature(Map);
end;

procedure WriteFound(Product: PChar; AcpiDeviceFound: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('ec');
  DebugWrite('Framework machine (');
  DebugWrite(Product);
  DebugWrite('): ChromeOS EC memory map at 0x');
  DebugWriteHex(Ports.MemoryMapBase, 3);
  if AcpiDeviceFound then
    DebugWriteLine(', ACPI device present')
  else
    DebugWriteLine(', no ACPI device (FRMWC004, GOOG0004) described');
  DebugEndMessage;
end;

function StartFrameworkEc(AcpiDeviceFound: Boolean): Boolean;
var
  Product: array[0..NameCapacity - 1] of Char;
  Map: TEcMemoryMap;
  Limit: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  if not IsFrameworkMachine(@Product[0], SizeOf(Product)) then
    Exit;
  InitializeMutex(CommandLock);
  Ports.ReadPort := @KernelReadPort;
  Ports.WritePort := @KernelWritePort;
  Ports.Sleep := @KernelSleep;
  Ports.Stall := @KernelStall;
  Ports.Now := @KernelNow;
  if not FindMemoryMap(Map) then
  begin
    Say('Framework machine, but no ChromeOS EC memory map at 0xE00 or 0x900 (an Intel model''s MEC controller ' +
      'is not driven): no battery limit, fans or sensors from it');
    Exit;
  end;
  WriteFound(@Product[0], AcpiDeviceFound);
  if not MemoryMapOffersProtocol3(Map) then
  begin
    Say('the controller does not offer host command protocol 3: not driven');
    Exit;
  end;
  if not Hello then
    Exit;
  ZeroMemory(@State, SizeOf(State));
  State.FanDuty := EcFanAutomatic;
  ReadVersion;
  ReadFeatures;
  State.HasChargeLimit := ReadChargeLimit(Limit);
  State.ChargeLimitPercent := Limit;
  TakeMemoryMap(Map);
  ReadSensorNames(State.Sensors);
  PreviousLevel := AcquireSpinLock(StateLock);
  State.Present := True;
  ReleaseSpinLock(StateLock, PreviousLevel);
  Present := True;
  Found := True;
  if State.HasChargeLimit then
  begin
    DebugBeginMessage;
    DebugWriteTag('battery');
    DebugWrite('charge limit (embedded controller): ');
    DebugWriteDecimal(Limit);
    DebugWriteLine('%');
    DebugEndMessage;
  end;
  WriteBatteryLine(State.Battery);
  WriteSensorLine(State.Sensors);
  Result := True;
end;

function FrameworkEcIsPresent: Boolean;
begin
  Result := Present;
end;

procedure GetFrameworkEcState(out State: TFrameworkEcState);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(StateLock);
  State := Drivers.FrameworkEc.State;
  ReleaseSpinLock(StateLock, PreviousLevel);
  State.Present := State.Present and Present;
  { What a stopped cell answers for is not known. }
  if not EcCellIsRunning(EcCellHwmon) then
  begin
    ZeroMemory(@State.Sensors, SizeOf(State.Sensors));
    State.FanDuty := EcFanAutomatic;
  end;
  if not EcCellIsRunning(EcCellChargeControl) then
    State.HasChargeLimit := False;
end;

function FrameworkEcWasFound: Boolean;
begin
  Result := Found;
end;

function FrameworkEcCells: TEcCells;
begin
  if not Found then
    Exit([]);
  Result := EcCellsOf(Features, FeaturesKnown, State.HasChargeLimit);
end;

procedure ReleaseFrameworkEc;
begin
  if not Found then
    Exit;
  AcquireMutex(CommandLock);
  Present := False;
  ReleaseMutex(CommandLock);
end;

function RetakeFrameworkEc: Boolean;
begin
  if not Found then
    Exit(False);
  AcquireMutex(CommandLock);
  Present := True;
  ReleaseMutex(CommandLock);
  Result := True;
end;

procedure SetEcCellRunning(Cell: TEcCell; Running: Boolean);
begin
  CellsManaged := True;
  CellRunning[Cell] := Running;
end;

function EcCellIsRunning(Cell: TEcCell): Boolean;
begin
  Result := not CellsManaged or CellRunning[Cell];
end;

{ --- Controls ------------------------------------------------------------------------------- }

function SetFrameworkChargeLimit(Percent: LongWord): LongInt;
var
  Parameters: array[0..2] of Byte;
  Answer: array[0..7] of Byte;
  Length: LongWord;
  Code: LongInt;
  Read: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  if not Present or not State.HasChargeLimit or not EcCellIsRunning(EcCellChargeControl) then
    Exit(ErrorNotFound);
  if (Percent < ChargeLimitLowest) or (Percent > 100) then
    Exit(ErrorInvalidArgument);
  if Percent = 100 then
    EncodeChargeLimit(EcChargeLimitDisable, 0, 0, @Parameters[0])
  else
    EncodeChargeLimit(EcChargeLimitSet, Byte(Percent), 0, @Parameters[0]);
  Code := Command(EcCommandChargeLimitControl, 0, @Parameters[0], 3, @Answer[0], SizeOf(Answer), Length);
  if Code <> EcResultSuccess then
  begin
    SayCommandFailed('setting the charge limit', Code);
    Exit(ErrorIo);
  end;
  if not ReadChargeLimit(Read) then
    Read := Percent;
  PreviousLevel := AcquireSpinLock(StateLock);
  State.ChargeLimitPercent := Read;
  ReleaseSpinLock(StateLock, PreviousLevel);
  DebugBeginMessage;
  DebugWriteTag('battery');
  DebugWrite('charge limit set to ');
  DebugWriteDecimal(Percent);
  DebugWrite('% (the controller reads back ');
  DebugWriteDecimal(Read);
  DebugWriteLine('%)');
  DebugEndMessage;
  Result := 0;
end;

function SetFrameworkFanDuty(Duty: LongWord): LongInt;
var
  Parameters: array[0..3] of Byte;
  Answer: array[0..7] of Byte;
  Length: LongWord;
  Code: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  if not Present or not EcCellIsRunning(EcCellHwmon) then
    Exit(ErrorNotFound);
  if (Duty > 100) and (Duty <> EcFanAutomatic) then
    Exit(ErrorInvalidArgument);
  if Duty = EcFanAutomatic then
    Code := Command(EcCommandAutomaticFanControl, 0, nil, 0, @Answer[0], SizeOf(Answer), Length)
  else
  begin
    EncodeFanDuty(Duty, @Parameters[0]);
    Code := Command(EcCommandSetFanDuty, 0, @Parameters[0], 4, @Answer[0], SizeOf(Answer), Length);
  end;
  if Code <> EcResultSuccess then
  begin
    SayCommandFailed('setting the fan duty', Code);
    Exit(ErrorIo);
  end;
  PreviousLevel := AcquireSpinLock(StateLock);
  State.FanDuty := Duty;
  ReleaseSpinLock(StateLock, PreviousLevel);
  DebugBeginMessage;
  DebugWriteTag('ec');
  if Duty = EcFanAutomatic then
    DebugWriteLine('fans back under the controller''s control')
  else
  begin
    DebugWrite('fans set by hand to ');
    DebugWriteDecimal(Duty);
    DebugWriteLine('%');
  end;
  DebugEndMessage;
  Result := 0;
end;

function SendFrameworkEcCommand(Code: Word; Version: Byte; Parameters: PByte; ParameterLength: LongWord;
  Response: PByte; Capacity: LongWord; out ResponseLength: LongWord): LongInt;
begin
  ResponseLength := 0;
  if not Present then
    Exit(EcTransferTimedOut);
  Result := Command(Code, Version, Parameters, ParameterLength, Response, Capacity, ResponseLength);
end;

end.
