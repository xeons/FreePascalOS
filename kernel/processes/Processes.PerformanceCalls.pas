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
  System calls on how the processors' clocks are driven
  (Kernel.ProcessorPerformance): the driver, the power profile, the
  thermal ceiling and an administrator's limits, the rated frequencies
  (CallGetPerformanceControl); each processor's request and the level
  applied (CallListProcessorPerformance); and the limits
  (CallSetPerformanceLimits, root). Anyone may read them.
}
unit Processes.PerformanceCalls;

{$mode objfpc}

interface

function PerformGetPerformanceControl(InformationAddress: QWord): Int64;
function PerformListProcessorPerformance(Address: QWord; Capacity: QWord): Int64;
function PerformSetPerformanceLimits(Minimum, Maximum: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Processors,
  Kernel.ProcessorPerformance,
  Kernel.PerformancePolicy,
  Kernel.Arch.ProcessorIdentity,
  Power.Performance,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

{ The top of the clock's range in megahertz: the platform's report (the
  Raspberry Pi's firmware), else what the processor is rated for. }
function TopMegahertz(const Control: TAbiPerformanceControl): LongWord;
begin
  Result := Control.ClockMaximumMegahertz;
  if Result = 0 then
    Result := Control.MaximumMegahertz;
end;

procedure FillPerformanceControl(out Control: TAbiPerformanceControl);
var
  Report: TProcessorClockReport;
  Minimum, Maximum: LongWord;
begin
  ZeroMemory(@Control, SizeOf(Control));
  CopyText(@Control.Driver[0], PerformanceDriverName, AbiClockNameCapacity);
  Control.Profile := CurrentPowerProfile;
  Control.CeilingLevel := PerformanceCeiling;
  GetPerformanceLimits(Minimum, Maximum);
  Control.MinimumLevel := Minimum;
  Control.MaximumLevel := Maximum;
  Control.ProcessorCount := ProcessorTotal;
  GetRatedFrequencies(Control.BaseMegahertz, Control.MaximumMegahertz);
  GetProcessorClockReport(Report);
  Control.ClockMinimumMegahertz := LongWord(Report.MinimumClockHertz div 1000000);
  Control.ClockMaximumMegahertz := LongWord(Report.MaximumClockHertz div 1000000);
  if not TextIsEqual(PerformanceDriverName, 'none') then
    Control.Flags := Control.Flags or PerformanceControlDriven
  else if Report.Scaling then
  begin
    { The Raspberry Pi's governor drives the clock through the
      firmware, by the profile but not by these levels. }
    CopyText(@Control.Driver[0], 'firmware mailbox', AbiClockNameCapacity);
    Control.Flags := Control.Flags or PerformanceControlDriven;
  end;
  if (Minimum > 0) or (Maximum < PerformanceScale) then
    Control.Flags := Control.Flags or PerformanceControlLimited;
  if Control.CeilingLevel < PerformanceScale then
    Control.Flags := Control.Flags or PerformanceControlThermalCeiling;
end;

function PerformGetPerformanceControl(InformationAddress: QWord): Int64;
var
  Control: TAbiPerformanceControl;
begin
  FillPerformanceControl(Control);
  if CopyToUser(InformationAddress, @Control, SizeOf(Control)) <> ErrorNone then
    Exit(Failure(ErrorBadAddress));
  Result := 0;
end;

function PerformListProcessorPerformance(Address: QWord; Capacity: QWord): Int64;
var
  Records: PAbiProcessorPerformance;
  Control: TAbiPerformanceControl;
  Count: LongWord;
  Index: LongWord;
  Processor: PProcessor;
  Top: LongWord;
begin
  Result := ProcessorTotal;
  if Capacity > ProcessorTotal then
    Count := ProcessorTotal
  else
    Count := LongWord(Capacity);
  if Count = 0 then
    Exit;
  Records := PAbiProcessorPerformance(AllocateZeroedKernelMemory(Count * SizeOf(TAbiProcessorPerformance)));
  if Records = nil then
    Exit(Failure(ErrorOutOfMemory));
  FillPerformanceControl(Control);
  Top := TopMegahertz(Control);
  Index := 0;
  while Index < Count do
  begin
    Processor := ProcessorByIndex(Index);
    if (Processor <> nil) and Processor^.IsOnline then
      Records[Index].Online := 1;
    Records[Index].RequestedLevel := RequestedPerformance(Index);
    Records[Index].AppliedLevel := AppliedPerformance(Index);
    Records[Index].Utilisation := ProcessorUtilisation(Index);
    if (Top > 0) and (Records[Index].AppliedLevel > 0) then
      Records[Index].EstimatedMegahertz := LongWord(QWord(Records[Index].AppliedLevel) * Top div PerformanceScale);
    Inc(Index);
  end;
  if CopyToUser(Address, Records, Count * SizeOf(TAbiProcessorPerformance)) <> ErrorNone then
    Result := Failure(ErrorBadAddress);
  FreeKernelMemory(Records);
end;

function PerformSetPerformanceLimits(Minimum, Maximum: QWord): Int64;
begin
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(Failure(ErrorNotPermitted));
  if (Minimum > PerformanceLevelScale) or (Maximum > PerformanceLevelScale) or (Minimum > Maximum) then
    Exit(Failure(ErrorInvalidArgument));
  if not SetPerformanceLimits(LongWord(Minimum), LongWord(Maximum)) then
    Exit(Failure(ErrorInvalidArgument));
  Result := 0;
end;

end.
