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
  The AMD power management controller (Drivers.AmdPmcMailbox says the
  protocol) around suspend to idle: the OS hint that lets the SMU take
  the package to S0i3, and the statistics that say whether it did.

  Found safely (StartAmdPmc, at start): nothing is touched unless the
  firmware describes the PMC (an ACPI device the amd-pmc driver has) and the
  root complex (00:00.0) is AMD's with a device id whose mailbox is
  known (Renoir/Cezanne, Rembrandt, Mendocino, Phoenix). Then the base
  is read from the SMN, mapped, its response register must read like a
  mailbox's (not all ones), and GET_VERSION must answer; only then is
  anything else sent. Logged:
    [pmc] AMD PMC (Phoenix, \_SB_.PEP_ AMDI0007): mailbox at 0xFE010000,
    SMU firmware 76.77.5 (program 0)

  Going into suspend to idle (EnterAmdPmcIdle, after every device and
  the LPS0 calls): the statistics table's address is asked once, its
  logging reset and started, the idle mask read, and the OS hint sent
  with 1. Coming out (LeaveAmdPmcIdle): the OS hint with 0, the
  statistics written out and read, the FCH's S0i3 entry and exit
  counters read (48 MHz), and all of it logged:
    [pmc] S0i3 reached: 1834 of 1902 ms in S0i3 (SMU), 1833 ms (FCH),
    hints 3, idle mask 0x003FFFF7
  or "S0i3 NOT reached ..." with the idle mask, whose clear bits name
  the blocks that kept the package awake.
}
unit Drivers.AmdPmc;

{$mode objfpc}
{$pointermath on}

interface

type
  TAmdPmcReport = record
    Present: Boolean;
    { The last suspend to idle. }
    Known: Boolean;
    ReachedS0i3: Boolean;
    S0i3Microseconds: QWord;
    FchS0i3Microseconds: QWord;
    IdleMask: LongWord;
  end;

{ At start (the platform thread); logs what it found. Again when the
  amd-pmc driver starts after a stop. }
procedure StartAmdPmc;
{ The amd-pmc driver stops (docs/architecture/stop-and-start.md): the
  PMC is not used any more and its mappings are given back. }
procedure StopAmdPmc;
function AmdPmcIsPresent: Boolean;
procedure EnterAmdPmcIdle;
procedure LeaveAmdPmcIdle(SleptMilliseconds: QWord);
procedure GetAmdPmcReport(out Report: TAmdPmcReport);
{ Io.BuiltinDrivers: the PMC as the low-power idle device
  (Power.PlatformProviders), which the platform thread starts and
  suspend to idle tells. }
procedure RegisterAmdPmcIdle;

implementation

uses
  Io.AcpiCoreDrivers,
  Io.DeviceNodes,
  Power.PlatformProviders,
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Arch.Cpu,
  Memory.DeviceMapping,
  Io.Pci,
  Io.PlatformDevices,
  Drivers.AmdPmcMailbox,
  Debug.Output;

const
  AmdVendorId = $1022;
  FchBase = $FED81100;
  FchMappingSize = $800;
  FchS0i3EntryLow = $30;
  FchS0i3EntryHigh = $34;
  FchS0i3ExitLow = $38;
  FchS0i3ExitHigh = $3C;
  FchTicksPerMicrosecond = 48;
  MetricsBytes = 96;

var
  Present: Boolean = False;
  Root: PPciDevice;
  RootDeviceId: Word;
  Registers: PByte;
  Fch: PByte;
  Mailbox: TPmcMailbox;
  Metrics: PByte;
  MetricsMapping: Pointer;
  MetricsMappingBytes: QWord;
  MetricsAsked: Boolean = False;
  FchEntryBefore: QWord;
  Report: TAmdPmcReport;

{ --- Registers -------------------------------------------------------------------- }

function ReadRegister(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Registers + Offset)^;
end;

procedure WriteRegister(Context: Pointer; Offset, Value: LongWord);
begin
  PLongWord(Registers + Offset)^ := Value;
end;

procedure Stall(Microseconds: LongWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

function ReadSmn(Address: LongWord): LongWord;
begin
  PciWrite32(Root, SmnIndexRegister, Address);
  Result := PciRead32(Root, SmnDataRegister);
end;

function ReadFch64(LowOffset, HighOffset: LongWord): QWord;
begin
  if Fch = nil then
    Exit(0);
  Result := (QWord(PLongWord(Fch + HighOffset)^) shl 32) or PLongWord(Fch + LowOffset)^;
end;

{ --- Log ---------------------------------------------------------------------------- }

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('pmc');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayFailed(Name: PChar; Response: LongInt);
begin
  DebugBeginMessage;
  DebugWriteTag('pmc');
  DebugWrite(Name);
  DebugWrite(': ');
  DebugWrite(PmcResponseName(Response));
  DebugWrite(' (0x');
  DebugWriteHex(LongWord(Response), 2);
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ --- Finding it --------------------------------------------------------------------- }

{ The device the amd-pmc driver has (Io.AcpiCoreDrivers, Linux's ids). }
function FindPmcDevice: PPlatformDevice;
begin
  Result := AcpiDriverDevice(AcpiDriverAmdPmc, 0);
end;

procedure WriteFound(Device: PPlatformDevice; Base: QWord; constref Version: TPmcVersion);
begin
  DebugBeginMessage;
  DebugWriteTag('pmc');
  DebugWrite('AMD PMC (');
  DebugWrite(PmcProcessorName(RootDeviceId));
  DebugWrite(', ');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(' ');
  DebugWrite(@Device^.HardwareId[0]);
  DebugWrite('): mailbox at 0x');
  DebugWriteHex(Base, 8);
  DebugWrite(', SMU firmware ');
  DebugWriteDecimal(Version.Major);
  DebugWrite('.');
  DebugWriteDecimal(Version.Minor);
  DebugWrite('.');
  DebugWriteDecimal(Version.Revision);
  DebugWrite(' (program ');
  DebugWriteDecimal(Version.Program_);
  DebugWriteLine(')');
  DebugEndMessage;
end;

procedure StartAmdPmc;
var
  Device: PPlatformDevice;
  Low: LongWord;
  High_: LongWord;
  Base: QWord;
  Response: LongInt;
  Answer: LongWord;
  Version: TPmcVersion;
  Alive: LongWord;
begin
  { Again after a stop: nothing of the last time is kept. }
  StopAmdPmc;
  Device := FindPmcDevice;
  if Device = nil then
    Exit;
  Root := FindPciFunction(0, 0, 0, 0);
  if (Root = nil) or (Root^.VendorId <> AmdVendorId) then
  begin
    Say('a PMC device is described, but the root complex is not AMD''s: not used');
    Exit;
  end;
  RootDeviceId := Root^.DeviceId;
  if not PmcKnowsProcessor(RootDeviceId) then
  begin
    DebugBeginMessage;
    DebugWriteTag('pmc');
    DebugWrite('root complex 1022:');
    DebugWriteHex(RootDeviceId, 4);
    DebugWriteLine(': its PMC mailbox is not known here: not used');
    DebugEndMessage;
    Exit;
  end;
  Low := ReadSmn(PmcBaseLowSmn);
  High_ := ReadSmn(PmcBaseHighSmn);
  Base := PmcRegisterBase(Low, High_);
  if (Base = 0) or ((Base and $FFF) <> 0) then
  begin
    Say('the SMN gives no register base: not used');
    Exit;
  end;
  Registers := PByte(MapDeviceMemory(Base, PmcMappingSize));
  if Registers = nil then
  begin
    Say('its registers could not be mapped: not used');
    Exit;
  end;
  Alive := ReadRegister(nil, PmcResponseRegister);
  if not PmcResponseLooksAlive(Alive) then
  begin
    DebugBeginMessage;
    DebugWriteTag('pmc');
    DebugWrite('the mailbox at 0x');
    DebugWriteHex(Base, 8);
    DebugWrite(' reads 0x');
    DebugWriteHex(Alive, 8);
    DebugWriteLine(' (not a mailbox): not used');
    DebugEndMessage;
    Exit;
  end;
  Mailbox.Read32 := @ReadRegister;
  Mailbox.Write32 := @WriteRegister;
  Mailbox.Stall := @Stall;
  Mailbox.Context := nil;
  Response := SendPmcMessage(Mailbox, PmcGetVersion, 0, True, Answer);
  if Response <> PmcResponseOk then
  begin
    SayFailed('GET_VERSION (the PMC is not used)', Response);
    Exit;
  end;
  DecodePmcVersion(Answer, Version);
  if Version.Major = 0 then
  begin
    Say('GET_VERSION answered version 0: not used');
    Exit;
  end;
  Fch := PByte(MapDeviceMemory(FchBase, FchMappingSize));
  WriteFound(Device, Base, Version);
  ZeroMemory(@Report, SizeOf(Report));
  Report.Present := True;
  Present := True;
end;

procedure StopAmdPmc;
begin
  Present := False;
  Report.Present := False;
  if Metrics <> nil then
    UnmapDeviceMemory(MetricsMapping, MetricsMappingBytes);
  Metrics := nil;
  MetricsMapping := nil;
  MetricsAsked := False;
  if Fch <> nil then
    UnmapDeviceMemory(Fch, FchMappingSize);
  Fch := nil;
  if Registers <> nil then
    UnmapDeviceMemory(Registers, PmcMappingSize);
  Registers := nil;
end;

function AmdPmcIsPresent: Boolean;
begin
  Result := Present;
end;

{ --- Suspend to idle ----------------------------------------------------------------- }

{ The statistics table's address (asked once) mapped. }
procedure FindMetrics;
var
  Low: LongWord;
  High_: LongWord;
  Address: QWord;
begin
  if MetricsAsked then
    Exit;
  MetricsAsked := True;
  if (SendPmcMessage(Mailbox, PmcLogDramAddressLow, 0, True, Low) <> PmcResponseOk) or
     (SendPmcMessage(Mailbox, PmcLogDramAddressHigh, 0, True, High_) <> PmcResponseOk) then
  begin
    Say('the SMU did not give its statistics table''s address: residency from the FCH only');
    Exit;
  end;
  Address := (QWord(High_) shl 32) or Low;
  if Address = 0 then
    Exit;
  MetricsMappingBytes := (Address and $FFF) + MetricsBytes;
  MetricsMapping := MapDeviceMemory(Address and not QWord($FFF), MetricsMappingBytes);
  Metrics := PByte(MetricsMapping);
  if Metrics <> nil then
    Metrics := Metrics + (Address and $FFF);
end;

procedure EnterAmdPmcIdle;
var
  Answer: LongWord;
  Response: LongInt;
begin
  if not Present then
    Exit;
  FindMetrics;
  if Metrics <> nil then
  begin
    SendPmcMessage(Mailbox, PmcLogReset, 0, False, Answer);
    SendPmcMessage(Mailbox, PmcLogStart, 0, False, Answer);
  end;
  FchEntryBefore := ReadFch64(FchS0i3EntryLow, FchS0i3EntryHigh);
  Response := SendPmcMessage(Mailbox, PmcOsHint, 1, False, Answer);
  if Response <> PmcResponseOk then
    SayFailed('OS hint (S0i3 may not be reached)', Response);
end;

procedure LeaveAmdPmcIdle(SleptMilliseconds: QWord);
var
  Answer: LongWord;
  Response: LongInt;
  Decoded: TPmcMetrics;
  HasMetrics: Boolean;
  Entry: QWord;
  ExitTime: QWord;
  FchKnown: Boolean;
begin
  if not Present then
    Exit;
  Response := SendPmcMessage(Mailbox, PmcOsHint, 0, False, Answer);
  HasMetrics := False;
  if Metrics <> nil then
  begin
    SendPmcMessage(Mailbox, PmcLogDumpData, 0, False, Answer);
    HasMetrics := DecodePmcMetrics(Metrics, MetricsBytes, Decoded);
  end;
  Entry := ReadFch64(FchS0i3EntryLow, FchS0i3EntryHigh);
  ExitTime := ReadFch64(FchS0i3ExitLow, FchS0i3ExitHigh);
  FchKnown := (Fch <> nil) and (Entry <> FchEntryBefore) and (ExitTime > Entry);
  Report.Known := True;
  Report.IdleMask := ReadRegister(nil, PmcIdleMaskRegister(RootDeviceId));
  Report.ReachedS0i3 := (HasMetrics and Decoded.LastReachedS0i3) or FchKnown;
  if HasMetrics then
    Report.S0i3Microseconds := Decoded.InS0i3Last
  else
    Report.S0i3Microseconds := 0;
  if FchKnown then
    Report.FchS0i3Microseconds := (ExitTime - Entry) div FchTicksPerMicrosecond
  else
    Report.FchS0i3Microseconds := 0;
  if Response <> PmcResponseOk then
    SayFailed('OS hint on the way out', Response);
  DebugBeginMessage;
  DebugWriteTag('pmc');
  if Report.ReachedS0i3 then
    DebugWrite('S0i3 reached: ')
  else
    DebugWrite('S0i3 NOT reached: ');
  if HasMetrics then
  begin
    DebugWriteDecimal(Report.S0i3Microseconds div 1000);
    DebugWrite(' of ');
    DebugWriteDecimal(SleptMilliseconds);
    DebugWrite(' ms in S0i3 (SMU), hints ');
    DebugWriteDecimal(Decoded.HintCount);
    DebugWrite(', S0i2 ');
    DebugWriteDecimal(Decoded.S0i2Microseconds div 1000);
    DebugWrite(' ms, ');
  end
  else
  begin
    DebugWrite('slept ');
    DebugWriteDecimal(SleptMilliseconds);
    DebugWrite(' ms, no SMU statistics, ');
  end;
  if FchKnown then
  begin
    DebugWriteDecimal(Report.FchS0i3Microseconds div 1000);
    DebugWrite(' ms (FCH), ');
  end
  else
    DebugWrite('FCH counters unchanged, ');
  DebugWrite('idle mask 0x');
  DebugWriteHex(Report.IdleMask, 8);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure GetAmdPmcReport(out Report: TAmdPmcReport);
begin
  Report := Drivers.AmdPmc.Report;
end;

{ The amd-pmc driver started: after a stop the PMC is found again (at
  boot the platform thread looks for it). }
procedure PmcDriverStarted(Node: PDeviceNode);
begin
  if Node^.StopCount > 0 then
    StartAmdPmc;
end;

procedure GetIdleReport(out Report: TLowPowerIdleReport);
var
  Pmc: TAmdPmcReport;
begin
  GetAmdPmcReport(Pmc);
  Report.Known := Pmc.Known;
  Report.ReachedS0i3 := Pmc.ReachedS0i3;
  Report.S0i3Microseconds := Pmc.S0i3Microseconds;
end;

procedure RegisterAmdPmcIdle;
var
  Operations: TLowPowerIdleOperations;
begin
  Operations.Start := @StartAmdPmc;
  Operations.Stop := @StopAmdPmc;
  Operations.Started := @PmcDriverStarted;
  Operations.Enter := @EnterAmdPmcIdle;
  Operations.Leave := @LeaveAmdPmcIdle;
  Operations.GetReport := @GetIdleReport;
  RegisterLowPowerIdleDevice(Operations);
end;

end.
