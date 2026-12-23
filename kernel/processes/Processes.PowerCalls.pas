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
  System calls for power: the processors' idle states, clock interrupts
  and clock rate (CallGetProcessorPower), the thermal zones
  (CallListThermalZones) and the batteries (CallListBatteries). Anyone
  may read them; nothing here runs AML (the batteries are the last
  reading Io.AcpiPower took). A machine whose ACPI describes no battery
  but whose Framework embedded controller reads one has that one listed
  ("embedded controller", in mA and mAh). The cycle count is _BIX's, or
  the controller's for the one ACPI battery whose firmware has none.
}
unit Processes.PowerCalls;

{$mode objfpc}

interface

function PerformGetProcessorPower(InformationAddress: QWord): Int64;
function PerformListThermalZones(BufferAddress, Capacity: QWord): Int64;
function PerformListBatteries(BufferAddress, Capacity: QWord): Int64;
function PerformGetPowerProfile: Int64;
function PerformSetPowerProfile(Profile: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Runtime.Memory,
  Hal.Platform,
  Kernel.Clock,
  Kernel.Processors,
  Kernel.ProcessorTime,
  Kernel.IdleStateDefinitions,
  Kernel.IdleStates,
  Firmware.AcpiBatteries,
  Io.AcpiPower,
  Drivers.FrameworkEc,
  Power.Performance,
  Power.ThermalZones,
  Kernel.ProcessorPerformance,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess;

function PerformGetPowerProfile: Int64;
begin
  Result := CurrentPowerProfile;
end;

function PerformSetPowerProfile(Profile: QWord): Int64;
begin
  if Profile > PowerProfilePowerSaver then
    Exit(-Int64(ErrorInvalidArgument));
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(-Int64(ErrorNotPermitted));
  SetPowerProfile(LongWord(Profile));
  Result := 0;
end;

procedure FillIdleStates(var Information: TAbiProcessorPower);
var
  Index: Integer;
  State: TIdleState;
begin
  Information.IdleStateCount := 0;
  Index := 0;
  while (Index < AbiIdleStateCapacity) and GetIdleState(Index, State) do
  begin
    CopyText(@Information.IdleStates[Index].Name[0], @State.Name[0], AbiIdleStateNameCapacity);
    Information.IdleStates[Index].ExitLatencyNanoseconds := State.ExitLatencyNanoseconds;
    Inc(Information.IdleStateCount);
    Inc(Index);
  end;
end;

procedure FillProcessors(var Information: TAbiProcessorPower);
var
  Index: LongWord;
  Entry: Integer;
  Processor: PProcessor;
  Usage: ^TAbiProcessorPowerUsage;
begin
  Information.ProcessorCount := 0;
  Index := 0;
  while (Index < ProcessorTotal) and (Index < AbiRecordProcessorSlots) do
  begin
    Processor := ProcessorByIndex(Index);
    Usage := @Information.Processors[Index];
    if (Processor <> nil) and Processor^.IsOnline then
    begin
      Usage^.Online := 1;
      Usage^.ClockInterrupts := Processor^.ClockInterruptCount;
      Usage^.TickInterrupts := Processor^.TickInterruptCount;
      Usage^.TimerInterrupts := Processor^.TimerInterruptCount;
      Usage^.WakeUpInterrupts := Processor^.WakeUpInterruptCount;
      Usage^.EarlyInterrupts := LongWord(Processor^.EarlyClockInterruptCount);
      for Entry := 0 to AbiIdleStateCapacity - 1 do
        if Entry < MaximumIdleStates then
          Usage^.IdleStateEntries[Entry] := Processor^.IdleStateEntries[Entry];
      GetProcessorTimes(Index, Usage^.BusyNanoseconds, Usage^.IdleNanoseconds);
    end;
    Inc(Information.ProcessorCount);
    Inc(Index);
  end;
end;

function PerformGetProcessorPower(InformationAddress: QWord): Int64;
var
  Information: TAbiProcessorPower;
  Report: TProcessorClockReport;
begin
  ZeroMemory(@Information, SizeOf(Information));
  Information.UptimeNanoseconds := ClockNanoseconds;
  FillIdleStates(Information);
  FillProcessors(Information);
  GetProcessorClockReport(Report);
  Information.ClockHertz := Report.ClockHertz;
  Information.MinimumClockHertz := Report.MinimumClockHertz;
  Information.MaximumClockHertz := Report.MaximumClockHertz;
  Information.PerformanceLimitPercent := PerformanceLimitPercent;
  if ClockIsTickless then
    Information.Flags := Information.Flags or ProcessorPowerTickless;
  if Report.Scaling then
    Information.Flags := Information.Flags or ProcessorPowerClockScaling;
  if Information.PerformanceLimitPercent < 100 then
    Information.Flags := Information.Flags or ProcessorPowerThrottled;
  if Report.FanControlled then
    Information.Flags := Information.Flags or ProcessorPowerFanControlled;
  if Report.FanRunning then
    Information.Flags := Information.Flags or ProcessorPowerFanRunning;
  CopyText(@Information.ClockSource[0], HalClockSourceName, SizeOf(Information.ClockSource));
  Result := -Int64(CopyToUser(InformationAddress, @Information, SizeOf(Information)));
end;

function PerformListThermalZones(BufferAddress, Capacity: QWord): Int64;
var
  Index: Integer;
  Listed: Integer;
  Zone: TThermalZone;
  Record_: TAbiThermalZone;
  Error: LongInt;
begin
  Index := 0;
  Listed := 0;
  while GetThermalZone(Index, Zone) do
  begin
    { A zone whose driver stopped is not there. }
    if Zone.Detached then
    begin
      Inc(Index);
      Continue;
    end;
    if QWord(Listed) < Capacity then
    begin
      ZeroMemory(@Record_, SizeOf(Record_));
      CopyText(@Record_.Name[0], @Zone.Name[0], AbiThermalZoneNameCapacity);
      Record_.Kind := Zone.Kind;
      Record_.TemperatureMilliCelsius := Zone.TemperatureMilliCelsius;
      Record_.PassiveMilliCelsius := Zone.PassiveMilliCelsius;
      Record_.CriticalMilliCelsius := Zone.CriticalMilliCelsius;
      Record_.LimitPercent := Zone.LimitPercent;
      Record_.PollMilliseconds := Zone.PollMilliseconds;
      Error := CopyToUser(BufferAddress + QWord(Listed) * SizeOf(Record_), @Record_, SizeOf(Record_));
      if Error <> 0 then
        Exit(-Int64(Error));
    end;
    Inc(Listed);
    Inc(Index);
  end;
  Result := Listed;
end;

function Known(Value: LongWord): LongWord;
begin
  if Value = AcpiBatteryUnknown then
    Result := BatteryValueUnknown
  else
    Result := Value;
end;

procedure DescribeBattery(constref Battery: TAcpiBattery; out Record_: TAbiBattery);
begin
  ZeroMemory(@Record_, SizeOf(Record_));
  CopyText(@Record_.Name[0], @Battery.Path[0], AbiBatteryTextCapacity);
  CopyText(@Record_.Model[0], @Battery.Model[0], AbiBatteryTextCapacity);
  CopyText(@Record_.Serial[0], @Battery.Serial[0], AbiBatteryTextCapacity);
  CopyText(@Record_.Technology[0], @Battery.BatteryType[0], AbiBatteryTextCapacity);
  Record_.Present := Ord(Battery.Present);
  Record_.PowerUnit := Battery.PowerUnit;
  Record_.DesignCapacity := BatteryValueUnknown;
  Record_.FullChargeCapacity := BatteryValueUnknown;
  Record_.RemainingCapacity := BatteryValueUnknown;
  Record_.PresentRate := BatteryValueUnknown;
  Record_.PresentVoltage := BatteryValueUnknown;
  Record_.DesignVoltage := BatteryValueUnknown;
  Record_.Percent := BatteryValueUnknown;
  Record_.CycleCount := BatteryValueUnknown;
  if Battery.HasInformation then
  begin
    Record_.CycleCount := Known(Battery.CycleCount);
    Record_.DesignCapacity := Known(Battery.DesignCapacity);
    Record_.FullChargeCapacity := Known(Battery.LastFullCapacity);
    Record_.DesignVoltage := Known(Battery.DesignVoltage);
  end;
  if Battery.HasStatus then
  begin
    Record_.State := Battery.State;
    Record_.RemainingCapacity := Known(Battery.RemainingCapacity);
    Record_.PresentRate := Known(Battery.PresentRate);
    Record_.PresentVoltage := Known(Battery.PresentVoltage);
  end;
  if (Record_.RemainingCapacity <> BatteryValueUnknown) and (Record_.FullChargeCapacity <> BatteryValueUnknown) and
     (Record_.FullChargeCapacity > 0) then
  begin
    Record_.Percent := LongWord(QWord(Record_.RemainingCapacity) * 100 div Record_.FullChargeCapacity);
    if Record_.Percent > 100 then
      Record_.Percent := 100;
  end;
end;

{ The embedded controller's battery, as ACPI's would be described;
  False without one. }
function DescribeControllerBattery(out Record_: TAbiBattery): Boolean;
var
  Ec: TFrameworkEcState;
begin
  ZeroMemory(@Record_, SizeOf(Record_));
  GetFrameworkEcState(Ec);
  if not Ec.Present or not Ec.Battery.Present or Ec.Battery.Invalid then
    Exit(False);
  CopyText(@Record_.Name[0], 'embedded controller', AbiBatteryTextCapacity);
  CopyText(@Record_.Model[0], @Ec.Battery.Model[0], AbiBatteryTextCapacity);
  CopyText(@Record_.Serial[0], @Ec.Battery.Serial[0], AbiBatteryTextCapacity);
  CopyText(@Record_.Technology[0], @Ec.Battery.Chemistry[0], AbiBatteryTextCapacity);
  Record_.Present := 1;
  Record_.PowerUnit := BatteryUnitCurrent;
  Record_.DesignCapacity := Ec.Battery.DesignCapacity;
  Record_.FullChargeCapacity := Ec.Battery.LastFullCapacity;
  Record_.RemainingCapacity := Ec.Battery.RemainingCapacity;
  Record_.PresentRate := Ec.Battery.Rate;
  Record_.PresentVoltage := Ec.Battery.Voltage;
  Record_.DesignVoltage := Ec.Battery.DesignVoltage;
  Record_.CycleCount := Ec.Battery.CycleCount;
  if Ec.Battery.Discharging then
    Record_.State := Record_.State or BatteryDischarging;
  if Ec.Battery.Charging then
    Record_.State := Record_.State or BatteryCharging;
  if Ec.Battery.Critical then
    Record_.State := Record_.State or BatteryCritical;
  Record_.Percent := BatteryValueUnknown;
  if Ec.Battery.LastFullCapacity > 0 then
  begin
    Record_.Percent := LongWord(QWord(Ec.Battery.RemainingCapacity) * 100 div Ec.Battery.LastFullCapacity);
    if Record_.Percent > 100 then
      Record_.Percent := 100;
  end;
  Result := True;
end;

{ An ACPI battery whose firmware does not count its cycles (_BIF, or
  _BIX without the figure): the embedded controller's count, where it
  has one and there is only the one battery it can be about. }
procedure AddControllerCycleCount(var Record_: TAbiBattery);
var
  Ec: TFrameworkEcState;
begin
  if (Record_.CycleCount <> BatteryValueUnknown) or (AcpiBatteryCount <> 1) then
    Exit;
  GetFrameworkEcState(Ec);
  if Ec.Present and Ec.Battery.Present and not Ec.Battery.Invalid and
     (Ec.Battery.CycleCount <> AcpiBatteryUnknown) then
    Record_.CycleCount := Ec.Battery.CycleCount;
end;

function PerformListBatteries(BufferAddress, Capacity: QWord): Int64;
var
  Index: Integer;
  Battery: TAcpiBattery;
  Record_: TAbiBattery;
  Error: LongInt;
begin
  Index := 0;
  while GetAcpiBattery(Index, Battery) do
  begin
    if QWord(Index) < Capacity then
    begin
      DescribeBattery(Battery, Record_);
      AddControllerCycleCount(Record_);
      Error := CopyToUser(BufferAddress + QWord(Index) * SizeOf(Record_), @Record_, SizeOf(Record_));
      if Error <> 0 then
        Exit(-Int64(Error));
    end;
    Inc(Index);
  end;
  if (Index = 0) and DescribeControllerBattery(Record_) then
  begin
    if Capacity > 0 then
    begin
      Error := CopyToUser(BufferAddress, @Record_, SizeOf(Record_));
      if Error <> 0 then
        Exit(-Int64(Error));
    end;
    Index := 1;
  end;
  Result := Index;
end;

end.
