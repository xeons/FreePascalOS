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
  Finding the serial ports.

  - ACPI device nodes (Io.AcpiBus) the drivers here bind, and device
    tree platform devices (Io.PlatformDevices): the ACPI namespace's 16550s
    (PNP0500, PNP0501: a PC's COM ports, with their I/O ports and IRQ)
    and PL011s (ARMH0011; ARMHB000, the SBSA generic UART), and a
    device tree's (arm,pl011, arm,pl011-axi: the Raspberry Pi 5's RP1
    UARTs, arm,sbsa-uart, ns16550a, ns16550, ns8250 and
    snps,dw-apb-uart, with reg-shift, reg-io-width and the clock from
    clock-frequency or the fixed clock "clocks" names).
  - Where I/O ports are real (x86-64), the four standard COM ports
    (3F8h, 2F8h, 3E8h, 2E8h on IRQ 4, 3, 4, 3) that no ACPI device
    described, if a UART answers there.

  The console's UART (Hal.SerialPort's: COM1, or the SPCR's or
  stdout-path's UART) is left out: the kernel keeps it for its log and
  the console (/dev/serial0, Drivers.SerialDevice).

  The ports are numbered from 1 (serial1, serial2...): a COM port at its
  standard address gets its COM number less one (COM2 is serial1), the
  others the lowest numbers left, in the order they were found.
}
unit Drivers.SerialPortDiscovery;

{$mode objfpc}

interface

uses
  Io.PlatformDevices,
  Drivers.SerialHardware;

const
  MaximumSerialPorts = 16;
  NoLegacyIrq = -1;

type
  TSerialPortFound = record
    { Where the registers are, which kind, the clock (Drivers.SerialHardware). }
    Hardware: TSerialHardware;
    { N of /dev/serialN, 1 or more. }
    Number: Integer;
    { The platform device it came from, nil for a standard COM port
      found by probing. }
    Platform: PPlatformDevice;
    { A probed COM port's ISA IRQ, else NoLegacyIrq. }
    LegacyIrq: Integer;
    { The clock was assumed (a COM port's standard 1.8432 MHz from ACPI
      or probing), not read from a description. }
    ClockIsStandard: Boolean;
  end;

  TSerialPortFoundRoutine = procedure(constref Found: TSerialPortFound);

{ The drivers of the ACPI namespace's UARTs: serial8250 (PNP0500,
  PNP0501: Linux's 8250_pnp has these among many) and pl011 (ARMH0011,
  ARMHB000: Linux's sbsa-uart and amba-pl011's ACPI ids), binding as the
  nodes are made: each node bound is a candidate DiscoverSerialPorts
  numbers. Io.BuiltinDrivers. }
procedure RegisterSerialPortDrivers;
{ Calls Found for every port, by number, with its registers mapped and a
  UART detected there. Returns how many there were. }
function DiscoverSerialPorts(Found: TSerialPortFoundRoutine): Integer;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.AcpiPlatformDrivers,
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Hal.PortIo,
  Hal.SerialPort,
  Io.PlatformProperties,
  Drivers.UartFormats;

const
  StandardComPortCount = 4;
  StandardComBases: array[0..StandardComPortCount - 1] of Word = ($3F8, $2F8, $3E8, $2E8);
  StandardComIrqs: array[0..StandardComPortCount - 1] of Integer = (4, 3, 4, 3);

  Uart16550Ids: array[0..6] of PChar = ('PNP0500', 'PNP0501', 'ns16550a', 'ns16550', 'ns8250',
    'snps,dw-apb-uart', nil);
  Pl011Ids: array[0..5] of PChar = ('ARMH0011', 'ARMHB000', 'arm,pl011', 'arm,pl011-axi', 'arm,sbsa-uart', nil);

var
  Candidates: array[0..MaximumSerialPorts - 1] of TSerialPortFound;
  CandidateCount: Integer;
  ConsoleIsPortIo: Boolean;
  ConsoleAddress: QWord;
  HasConsole: Boolean;

var
  ConsoleKnown: Boolean;

{ Where the console's UART is, asked once (the ACPI drivers probe before
  DiscoverSerialPorts runs). }
procedure KnowConsole;
begin
  if ConsoleKnown then
    Exit;
  HasConsole := SerialConsoleLocation(ConsoleIsPortIo, ConsoleAddress);
  ConsoleKnown := True;
end;

function IsConsoleUart(IsPortIo: Boolean; Address: QWord): Boolean;
begin
  KnowConsole;
  Result := HasConsole and (IsPortIo = ConsoleIsPortIo) and (Address = ConsoleAddress);
end;

function IsKnownBase(Base: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to CandidateCount - 1 do
    if Candidates[Index].Hardware.IsPortIo and (Candidates[Index].Hardware.PortBase = Base) then
      Exit(True);
  Result := False;
end;

procedure AddCandidate(constref Found: TSerialPortFound);
begin
  if CandidateCount = MaximumSerialPorts then
    Exit;
  Candidates[CandidateCount] := Found;
  Inc(CandidateCount);
end;

{ The UART clock a device tree node or _DSD gives: clock-frequency, or
  that of the fixed clock its first "clocks" entry names. 0 if none. }
function DescribedClock(Device: PPlatformDevice): LongWord;
var
  Value: QWord;
  Clocks: TDeviceTreeProperty;
  ClockNode: LongInt;
  Frequency: LongWord;
begin
  if PlatformPropertyInteger(Device, 'clock-frequency', Value) and (Value <= High(LongWord)) then
    Exit(LongWord(Value));
  Result := 0;
  if (Device^.DeviceTreeNode = NoDeviceTreeNode) or not DeviceTreeIsAvailable then
    Exit;
  if not FindProperty(SystemDeviceTree^, Device^.DeviceTreeNode, 'clocks', Clocks) or
     (PropertyCellCount(Clocks) = 0) then
    Exit;
  ClockNode := FindNodeByPhandle(SystemDeviceTree^, PropertyCell(Clocks, 0));
  if (ClockNode <> NoNode) and ReadCellProperty(SystemDeviceTree^, ClockNode, 'clock-frequency', Frequency) then
    Result := Frequency;
end;

function PropertyOr(Device: PPlatformDevice; Name: PChar; Default: LongWord): LongWord;
var
  Value: QWord;
begin
  if PlatformPropertyInteger(Device, Name, Value) and (Value <= 8) then
    Result := LongWord(Value)
  else
    Result := Default;
end;

{ A platform device's registers: its first I/O range or memory range. }
function LocateRegisters(Device: PPlatformDevice; var Found: TSerialPortFound): Boolean;
var
  Start, Length: QWord;
  Mapped: Pointer;
begin
  if Device^.Resources.IoCount > 0 then
  begin
    Start := Device^.Resources.Io[0].Start;
    if (Start = 0) or (Start > $FFF8) or IsConsoleUart(True, Start) or IsKnownBase(Word(Start)) then
      Exit(False);
    Found.Hardware.IsPortIo := True;
    Found.Hardware.PortBase := Word(Start);
    Found.Hardware.PhysicalAddress := Start;
    Exit(True);
  end;
  if not PlatformMemoryRange(Device, 0, Start, Length) or IsConsoleUart(False, Start) then
    Exit(False);
  Mapped := MapPlatformMemory(Device, 0, Length);
  if Mapped = nil then
    Exit(False);
  Found.Hardware.IsPortIo := False;
  Found.Hardware.PhysicalAddress := Start;
  Found.Hardware.Registers := PByte(Mapped);
  Result := True;
end;

procedure StartCandidate(Device: PPlatformDevice; Kind: TSerialHardwareKind; out Found: TSerialPortFound);
begin
  FillMemory(@Found, SizeOf(Found), 0);
  Found.Hardware.Kind := Kind;
  Found.Hardware.RegisterWidth := 1;
  Found.Platform := Device;
  Found.LegacyIrq := NoLegacyIrq;
end;

{ The device is the console's UART: the driver has it (as Linux's 8250
  driver has the console's port), but it is no candidate: the kernel
  keeps it for its log and /dev/serial0. }
function IsConsoleDevice(Device: PPlatformDevice): Boolean;
var
  Start, Length: QWord;
begin
  if Device^.Resources.IoCount > 0 then
    Exit(IsConsoleUart(True, Device^.Resources.Io[0].Start));
  Result := PlatformMemoryRange(Device, 0, Start, Length) and IsConsoleUart(False, Start);
end;

function Probe16550(Device: PPlatformDevice): Boolean;
var
  Found: TSerialPortFound;
begin
  if IsConsoleDevice(Device) then
    Exit(True);
  StartCandidate(Device, SerialHardware16550, Found);
  if not LocateRegisters(Device, Found) then
    Exit(False);
  if PlatformDeviceHasId(Device, 'snps,dw-apb-uart') then
    Found.Hardware.ReportedKind := SerialKindDesignWare;
  if not Found.Hardware.IsPortIo then
  begin
    Found.Hardware.RegisterShift := PropertyOr(Device, 'reg-shift', 0);
    Found.Hardware.RegisterWidth := PropertyOr(Device, 'reg-io-width', 1);
    if Found.Hardware.RegisterWidth <> 4 then
      Found.Hardware.RegisterWidth := 1;
  end;
  Found.Hardware.Clock := DescribedClock(Device);
  if (Found.Hardware.Clock = 0) and Found.Hardware.IsPortIo then
  begin
    Found.Hardware.Clock := StandardUartClock;
    Found.ClockIsStandard := True;
  end;
  if not DetectSerialHardware(Found.Hardware) then
    Exit(False);
  AddCandidate(Found);
  Result := True;
end;

function ProbePl011(Device: PPlatformDevice): Boolean;
var
  Found: TSerialPortFound;
begin
  if IsConsoleDevice(Device) then
    Exit(True);
  StartCandidate(Device, SerialHardwarePl011, Found);
  if not LocateRegisters(Device, Found) or Found.Hardware.IsPortIo then
    Exit(False);
  Found.Hardware.IsSbsaSubset := PlatformDeviceHasId(Device, 'ARMHB000') or
    PlatformDeviceHasId(Device, 'arm,sbsa-uart');
  Found.Hardware.Clock := DescribedClock(Device);
  if not DetectSerialHardware(Found.Hardware) then
    Exit(False);
  AddCandidate(Found);
  Result := True;
end;

const
  Uart16550Driver: TPlatformDriver = (
    Name: 'serial';
    Ids: @Uart16550Ids[0];
    Probe: @Probe16550);
  Pl011Driver: TPlatformDriver = (
    Name: 'serial';
    Ids: @Pl011Ids[0];
    Probe: @ProbePl011);

procedure RegisterSerialPortDrivers;
begin
  RegisterAcpiPlatformDriver(Uart16550Driver, 'serial8250', DeviceBusAcpi, DeviceServiceBuses);
  RegisterAcpiPlatformDriver(Pl011Driver, 'pl011', DeviceBusAcpi, DeviceServiceBuses);
end;

{ The standard COM ports nothing described, where a UART answers. }
procedure ProbeStandardComPorts;
var
  Index: Integer;
  Found: TSerialPortFound;
begin
  if PortIoNeedsWindow then
    Exit;
  for Index := 0 to StandardComPortCount - 1 do
  begin
    if IsConsoleUart(True, StandardComBases[Index]) or IsKnownBase(StandardComBases[Index]) then
      Continue;
    StartCandidate(nil, SerialHardware16550, Found);
    Found.Hardware.IsPortIo := True;
    Found.Hardware.PortBase := StandardComBases[Index];
    Found.Hardware.PhysicalAddress := StandardComBases[Index];
    Found.Hardware.Clock := StandardUartClock;
    Found.ClockIsStandard := True;
    Found.LegacyIrq := StandardComIrqs[Index];
    if DetectSerialHardware(Found.Hardware) then
      AddCandidate(Found);
  end;
end;

{ A COM port's number from its standard address, else 0. }
function StandardNumber(constref Found: TSerialPortFound): Integer;
var
  Index: Integer;
begin
  if Found.Hardware.IsPortIo then
    for Index := 1 to StandardComPortCount - 1 do
      if Found.Hardware.PortBase = StandardComBases[Index] then
        Exit(Index);
  Result := 0;
end;

procedure NumberCandidates;
var
  Used: array[0..MaximumSerialPorts] of Boolean;
  Index: Integer;
  Number: Integer;
begin
  FillMemory(@Used, SizeOf(Used), 0);
  { serial0 is the console's. }
  Used[0] := True;
  for Index := 0 to CandidateCount - 1 do
  begin
    Number := StandardNumber(Candidates[Index]);
    Candidates[Index].Number := Number;
    if Number > 0 then
      Used[Number] := True;
  end;
  for Index := 0 to CandidateCount - 1 do
    if Candidates[Index].Number = 0 then
    begin
      Number := 1;
      while Used[Number] do
        Inc(Number);
      Candidates[Index].Number := Number;
      Used[Number] := True;
    end;
end;

function DiscoverSerialPorts(Found: TSerialPortFoundRoutine): Integer;
var
  Number: Integer;
  Index: Integer;
begin
  { The ACPI namespace's UARTs are candidates already (their drivers
    bound their nodes); a device tree's are bound here. }
  KnowConsole;
  BindPlatformDriver(Uart16550Driver);
  BindPlatformDriver(Pl011Driver);
  ProbeStandardComPorts;
  NumberCandidates;
  for Number := 1 to MaximumSerialPorts do
    for Index := 0 to CandidateCount - 1 do
      if Candidates[Index].Number = Number then
        Found(Candidates[Index]);
  Result := CandidateCount;
end;

end.
