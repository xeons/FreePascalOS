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
  proc_thermal (legacy PCI): the processor's thermal device, PCI function
  0:0.1 of Intel's older parts, as Linux 7.3.7's
  processor_thermal_device_pci_legacy.c with processor_thermal_device.c
  (proc_thermal_add). Matched as Linux matches: Broadwell 1603h, Braswell
  22DCh, Broxton 0A8Ch, 1A8Ch, 4A8Ch and Apollo Lake 5A8Ch (the Acer's),
  Cannon Lake 5A03h, Coffee Lake 3E83h, Gemini Lake 318Ch (the
  E210MA's), Haswell 0A03h, Ice Lake 8A03h, Jasper Lake 4E03h, Skylake
  1903h, Tiger Lake 9A03h. It needs the function's ACPI companion (TCPU,
  B0D4) and its PPCC (the power limits, kept as the node's properties
  ppcc.N.*, Linux's power_limit_N_*; read again on Notify 83h). Its zone
  is an INT340x zone (Drivers.Int340xZones) named by the companion: from
  _TMP if that answers, else (TjMax in IA32_TEMPERATURE_TARGET, not 0)
  the hottest core: TjMax minus IA32_THERM_STATUS's digital readout of
  each processor, valid only with bit 31 (intel_tcc_get_temp; the
  readout and TCC offset masks by processor model as intel_tcc.c's
  table: 7Fh and 7Fh on Goldmont and Goldmont Plus, these laptops).
  tcc_offset_degree_celsius (IA32_TEMPERATURE_TARGET bits 24 up, by the
  mask) is the node's property; suspend keeps it ("failed to save
  offset" when it cannot be read), resume reads PPCC again and writes
  the offset back unless the register is locked (bit 31)
  (proc_thermal_suspend, proc_thermal_resume). Failing to install the
  Notify handler fails the start. Left out: Braswell's IOSF DTS sensors
  (Linux's only for 22DCh), the RAPL and other MMIO features (none of
  these IDs has them in Linux's table but Ice Lake, Skylake and Tiger
  Lake: RAPL, FIVR, WT_REQ), and writing the offset from user space
  (no writable device properties here).
}
unit Drivers.ProcessorThermal;

{$mode objfpc}

interface

procedure RegisterProcessorThermalDriver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.DptfTables,
  {$ifdef CPUX86_64}
  Kernel.Arch.Cpu,
  Power.EveryProcessor,
  {$endif}
  Io.TextBuffers,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.AcpiNamespace,
  Io.AcpiDeviceNotify,
  Io.PowerManagement,
  Power.ThermalZones,
  Drivers.Int340xZones,
  Debug.Output;

const
  VendorIntel = $8086;
  DeviceIdCount = 15;
  DeviceIds: array[0..DeviceIdCount - 1] of Word = ($1603, $22DC, $0A8C, $1A8C, $4A8C, $5A8C, $5A03, $3E83,
    $318C, $0A03, $8A03, $4E03, $1903, $9A03, $0000);
  PowerCapabilityChanged = $83;
  TemperatureTarget = $1A2;
  ThermalStatus = $19C;
  ReadingValid = LongWord(1) shl 31;

type
  PProcessorThermal = ^TProcessorThermal;
  TProcessorThermal = record
    Node: PDeviceNode;
    Companion: PAmlNode;
    Zone: PInt340xZone;
    Limits: TProcessorPowerLimits;
    Notified: Boolean;
    SavedOffset: LongInt;
  end;

  TCoreReading = record
    TjMax: LongInt;
    Hottest: LongInt;
    Valid: Boolean;
    Failed: Boolean;
  end;

{ proc_thermal_read_ppcc: False if PPCC is missing or bad. }
function ReadPowerLimits(Thermal: PProcessorThermal): Boolean;
var
  Value: TAmlValue;
begin
  LockAmlInterpreter;
  Result := EvaluatePath(Thermal^.Companion, 'PPCC', nil, 0, Value);
  if Result then
  begin
    Result := ParseProcessorPowerLimits(Value, Thermal^.Limits);
    ReleaseValue(Value);
    if not Result then
      DebugWriteLine('[proc_thermal] Invalid PPCC data');
  end;
  UnlockAmlInterpreter;
end;

procedure SetLimit(Thermal: PProcessorThermal; Index: Integer; Field: PChar; Value: Int64);
var
  Name: array[0..39] of Char;
begin
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'ppcc.');
  AppendDecimalText(@Name[0], SizeOf(Name), LongWord(Index));
  AppendText(@Name[0], SizeOf(Name), Field);
  SetNodeIntegerProperty(Thermal^.Node, @Name[0], Value);
end;

procedure PublishPowerLimits(Thermal: PProcessorThermal);
var
  Index: Integer;
begin
  for Index := 0 to Thermal^.Limits.Count - 1 do
  begin
    { Linux shows the milliwatts times 1000 as "_uw". }
    SetLimit(Thermal, Index, '.min_uw', Int64(Thermal^.Limits.Limits[Index].MinimumMilliwatts) * 1000);
    SetLimit(Thermal, Index, '.max_uw', Int64(Thermal^.Limits.Limits[Index].MaximumMilliwatts) * 1000);
    SetLimit(Thermal, Index, '.step_uw', Int64(Thermal^.Limits.Limits[Index].StepMilliwatts) * 1000);
    SetLimit(Thermal, Index, '.tmin_us', Int64(Thermal^.Limits.Limits[Index].ShortestMicroseconds) * 1000);
    SetLimit(Thermal, Index, '.tmax_us', Int64(Thermal^.Limits.Limits[Index].LongestMicroseconds) * 1000);
  end;
end;

{$ifdef CPUX86_64}
function ReadTjMax: LongInt;
begin
  Result := LongInt((ReadModelSpecificRegister(TemperatureTarget) shr 16) and $FF);
end;

function HasDigitalSensor: Boolean;
var
  Cpuid: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Cpuid);
  Result := False;
  if not ((Cpuid.Ebx = $756E6547) and (Cpuid.Edx = $49656E69) and (Cpuid.Ecx = $6C65746E) and (Cpuid.Eax >= 6)) then
    Exit;
  ExecuteCpuid(6, 0, Cpuid);
  Result := (Cpuid.Eax and 1) <> 0;
end;

var
  TccOffsetMask: LongWord = $7F;
  ReadoutMask: LongWord = $FF;
  MasksKnown: Boolean;

{ intel_tcc_init's table for the models these IDs come with (family 6),
  the default 7Fh and FFh for the rest. }
procedure ChooseTccMasks;
var
  Cpuid: TCpuidResult;
  Family, Model: LongWord;
begin
  if MasksKnown then
    Exit;
  MasksKnown := True;
  ExecuteCpuid(1, 0, Cpuid);
  Family := (Cpuid.Eax shr 8) and $F;
  Model := (Cpuid.Eax shr 4) and $F;
  if (Family = 6) or (Family = 15) then
    Model := Model or (((Cpuid.Eax shr 16) and $F) shl 4);
  if Family <> 6 then
    Exit;
  case Model of
    { Haswell (temp_nehalem): no offset. }
    $3C, $45, $46:
      begin
        TccOffsetMask := 0;
        ReadoutMask := $7F;
      end;
    { temp_broadwell. }
    $3D, $47, $4E, $5E, $8E, $9E, $A5, $A6, $66, $7D, $7E, $4C, $9C:
      begin
        TccOffsetMask := $3F;
        ReadoutMask := $7F;
      end;
    { temp_goldmont: Apollo Lake, Gemini Lake. }
    $5C, $7A:
      begin
        TccOffsetMask := $7F;
        ReadoutMask := $7F;
      end;
    { temp_tigerlake. }
    $8C, $8D:
      begin
        TccOffsetMask := $3F;
        ReadoutMask := $FF;
      end;
  end;
end;

{ intel_tcc_get_offset: -1 without one. }
function ReadTccOffset: LongInt;
begin
  ChooseTccMasks;
  if not HasDigitalSensor then
    Exit(-1);
  Result := LongInt((ReadModelSpecificRegister(TemperatureTarget) shr 24) and TccOffsetMask);
end;

{ intel_tcc_set_offset. }
function WriteTccOffset(Offset: LongInt): Boolean;
var
  Value: QWord;
begin
  ChooseTccMasks;
  Result := False;
  if (TccOffsetMask = 0) or (Offset < 0) or (LongWord(Offset) > TccOffsetMask) then
    Exit;
  Value := ReadModelSpecificRegister(TemperatureTarget);
  { Locked. }
  if (Value and (QWord(1) shl 31)) <> 0 then
    Exit;
  Value := (Value and not (QWord(TccOffsetMask) shl 24)) or (QWord(Offset) shl 24);
  WriteModelSpecificRegister(TemperatureTarget, Value);
  Result := True;
end;

{ On each processor in turn (Power.EveryProcessor). }
procedure ReadCore(Context: Pointer);
var
  Reading: ^TCoreReading;
  Status: LongWord;
  Temperature: LongInt;
begin
  Reading := Context;
  if Reading^.Failed then
    Exit;
  Status := LongWord(ReadModelSpecificRegister(ThermalStatus));
  if (Status and ReadingValid) = 0 then
  begin
    Reading^.Failed := True;
    Exit;
  end;
  Temperature := Reading^.TjMax - LongInt((Status shr 16) and ReadoutMask);
  if not Reading^.Valid or (Temperature > Reading^.Hottest) then
    Reading^.Hottest := Temperature;
  Reading^.Valid := True;
end;

function ReadHottestCore(Zone: PInt340xZone; out MilliCelsius: LongInt): Boolean;
var
  Reading: TCoreReading;
begin
  MilliCelsius := NoTripPoint;
  ChooseTccMasks;
  Reading.TjMax := ReadTjMax;
  Reading.Hottest := 0;
  Reading.Valid := False;
  Reading.Failed := Reading.TjMax = 0;
  if not Reading.Failed then
    RunOnEveryProcessor(@ReadCore, @Reading);
  Result := Reading.Valid and not Reading.Failed;
  if Result then
    MilliCelsius := Reading.Hottest * 1000;
end;
{$endif}

function ChooseReader(Thermal: PProcessorThermal): TInt340xReader;
var
  Value: TAmlValue;
  HasTemperature: Boolean;
begin
  Result := nil;
  LockAmlInterpreter;
  HasTemperature := EvaluatePath(Thermal^.Companion, '_TMP', nil, 0, Value);
  if HasTemperature then
    ReleaseValue(Value);
  UnlockAmlInterpreter;
  {$ifdef CPUX86_64}
  if not HasTemperature and HasDigitalSensor and (ReadTjMax > 0) then
    Result := @ReadHottestCore;
  {$endif}
end;

procedure SuspendProcessorThermal(Context: Pointer);
var
  Thermal: PProcessorThermal;
begin
  Thermal := PProcessorThermal(Context);
  Thermal^.SavedOffset := -1;
  {$ifdef CPUX86_64}
  Thermal^.SavedOffset := ReadTccOffset;
  {$endif}
  if Thermal^.SavedOffset < 0 then
    DebugWriteLine('[proc_thermal] failed to save offset (-19)');
end;

procedure ResumeProcessorThermal(Context: Pointer);
var
  Thermal: PProcessorThermal;
begin
  Thermal := PProcessorThermal(Context);
  if ReadPowerLimits(Thermal) then
    PublishPowerLimits(Thermal);
  {$ifdef CPUX86_64}
  if Thermal^.SavedOffset >= 0 then
    WriteTccOffset(Thermal^.SavedOffset);
  {$endif}
end;

procedure NoteProcessorThermal(Context: Pointer; Value: LongWord);
var
  Thermal: PProcessorThermal;
begin
  Thermal := PProcessorThermal(Context);
  if Value <> PowerCapabilityChanged then
    Exit;
  if ReadPowerLimits(Thermal) then
    PublishPowerLimits(Thermal);
  UpdateInt340xZone(Thermal^.Zone);
end;

function StartProcessorThermal(Node: PDeviceNode): TDeviceStartStatus;
var
  Thermal: PProcessorThermal;
  Reader: TInt340xReader;
  {$ifdef CPUX86_64}
  Offset: LongInt;
  {$endif}
begin
  Result := DeviceStartFailed;
  if Node^.FirmwareCompanion = nil then
  begin
    SetNodeReason(Node, 'no ACPI companion');
    Exit;
  end;
  Thermal := AllocateZeroedKernelMemory(SizeOf(TProcessorThermal));
  if Thermal = nil then
    Exit;
  Thermal^.Node := Node;
  Thermal^.Companion := PAmlNode(Node^.FirmwareCompanion);
  if not ReadPowerLimits(Thermal) then
  begin
    SetNodeReason(Node, 'the companion has no valid PPCC');
    FreeKernelMemory(Thermal);
    Exit;
  end;
  Reader := ChooseReader(Thermal);
  Thermal^.Zone := AddInt340xZone(Thermal^.Companion, Node, Reader, Thermal);
  if Thermal^.Zone = nil then
  begin
    FreeKernelMemory(Thermal);
    Exit;
  end;
  Thermal^.Notified := InstallAcpiDeviceNotify(Thermal^.Companion, @NoteProcessorThermal, Thermal);
  if not Thermal^.Notified then
  begin
    RemoveInt340xZone(Thermal^.Zone);
    FreeKernelMemory(Thermal);
    Exit;
  end;
  PublishPowerLimits(Thermal);
  {$ifdef CPUX86_64}
  Offset := ReadTccOffset;
  if Offset >= 0 then
    SetNodeIntegerProperty(Node, 'tcc_offset_degree_celsius', Offset);
  {$endif}
  Thermal^.SavedOffset := -1;
  RegisterPowerHandler('proc_thermal', PowerStageDevices, @SuspendProcessorThermal, @ResumeProcessorThermal,
    Thermal);
  Node^.DriverContext := Thermal;
  DebugBeginMessage;
  DebugWriteTag('proc_thermal');
  DebugWrite(@Node^.FirmwarePath[0]);
  DebugWrite(': thermal zone ');
  DebugWrite(@Thermal^.Zone^.Name[0]);
  if Assigned(Reader) then
    DebugWrite(' (the hottest core)')
  else
    DebugWrite(' (_TMP)');
  DebugWrite(', ');
  DebugWriteDecimal(LongWord(Thermal^.Limits.Count));
  DebugWriteLine(' power limits');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

function StopProcessorThermal(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Thermal: PProcessorThermal;
begin
  Result := True;
  Thermal := PProcessorThermal(Node^.DriverContext);
  if Thermal = nil then
    Exit;
  UnregisterPowerHandlersWith(Thermal);
  if Thermal^.Notified then
    RemoveAcpiDeviceNotify(Thermal^.Companion);
  Thermal^.Notified := False;
  RemoveInt340xZone(Thermal^.Zone);
end;

procedure RemoveProcessorThermal(Node: PDeviceNode);
begin
  if Node^.DriverContext <> nil then
    FreeKernelMemory(Node^.DriverContext);
  Node^.DriverContext := nil;
end;

var
  Matches: array[0..DeviceIdCount - 1] of TDeviceMatch;
  Description: TDriverDescription;

procedure RegisterProcessorThermalDriver;
var
  Index: Integer;
begin
  PrepareAcpiDeviceNotify;
  for Index := 0 to DeviceIdCount - 2 do
    Matches[Index] := PciDeviceMatch(VendorIntel, DeviceIds[Index], nil);
  Matches[DeviceIdCount - 1] := EndOfMatches;
  Description.StopDevice := @StopProcessorThermal;
  Description.RemoveDevice := @RemoveProcessorThermal;
  RegisterPciDriver(Description, 'proc_thermal', @Matches[0], DeviceServiceIoSystem, @StartProcessorThermal);
end;

end.
