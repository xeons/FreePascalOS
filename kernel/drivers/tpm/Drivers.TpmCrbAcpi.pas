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
  tpm_crb's ACPI driver (Linux 7.3.7's crb_acpi_probe): MSFT0101 with
  the TPM2 table's start method 2 (ACPI start), 7 (command buffer:
  Intel PTT, the E210MA's at FED40040h) or 8 (command buffer with ACPI
  start); other values go on as in Linux (started through ctrl_start,
  as for any MSFT0101). Start method 6 is the TIS FIFO's (tpm_tis); 11
  and 15 are Arm's and 13 AMD Pluton's doorbell, not done here
  (declined with a message). The control area and buffers come from the device's memory
  ranges (at most three; "TPM2 ACPI table defines too many memory
  resources" past that) and the table's control address
  (Drivers.TpmCrb), the chip from Drivers.TpmChips. On AMD processors
  the random number generator is off ("Disabling hwrng"), as Linux.
}
unit Drivers.TpmCrbAcpi;

{$mode objfpc}

interface

procedure RegisterTpmCrbDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Clock,
  Kernel.Scheduler,
  Runtime.Atomic,
  {$ifdef CPUX86_64}
  Kernel.Arch.Cpu,
  {$endif}
  Firmware.Acpi,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceFunctions,
  Io.DeviceNodes,
  Io.AcpiNamespace,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Drivers.TpmTransport,
  Drivers.TpmCrb,
  Drivers.TpmChips,
  Debug.Output;

const
  { struct acpi_table_tpm2 without its start method parameters. }
  TpmTableBytes = 52;
  MaximumMappings = 4;
  { 6BBF6CAB-5463-4714-B7CD-F0203C0368D4 as _DSM takes it. }
  CrbAcpiStartUuid: TAcpiUuid = ($AB, $6C, $BF, $6B, $63, $54, $14, $47, $B7, $CD, $F0, $20, $3C, $03, $68, $D4);
  CrbAcpiStartRevision = 1;
  CrbAcpiStartFunction = 1;
  ErrorNoSuchDeviceOrAddress = -6;

type
  TTpmTable = packed record
    Header: TAcpiTableHeader;
    PlatformClass: Word;
    Reserved: Word;
    ControlAddress: QWord;
    StartMethod: LongWord;
  end;
  PTpmTable = ^TTpmTable;

  TMapping = record
    Address: Pointer;
    Length: QWord;
  end;

  PCrbDevice = ^TCrbDevice;
  TCrbDevice = record
    Crb: TTpmCrb;
    Node: PAmlNode;
    Chip: PTpmChip;
    MappingCount: Integer;
    Mappings: array[0..MaximumMappings - 1] of TMapping;
  end;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('tpm_crb');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure LogCrb(Context: Pointer; Text: PChar; HasNumber: Boolean; Number: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('tpm_crb');
  DebugWrite(Text);
  if HasNumber then
  begin
    DebugWrite(' ');
    DebugWriteSignedDecimal(Number);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function ReadCrbRegister(Address: Pointer): LongWord;
begin
  Result := PLongWord(Address)^;
  FullMemoryBarrier;
end;

procedure WriteCrbRegister(Address: Pointer; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Address)^ := Value;
  FullMemoryBarrier;
end;

function Clock: QWord;
begin
  Result := UptimeMilliseconds;
end;

procedure Pause(Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

function MapCrbRange(Context: Pointer; Physical: QWord; Length: LongWord): PByte;
var
  Device: PCrbDevice;
begin
  Device := PCrbDevice(Context);
  Result := nil;
  if (Length = 0) or (Device^.MappingCount = MaximumMappings) then
    Exit;
  Result := PByte(MapDeviceMemory(Physical, Length));
  if Result = nil then
    Exit;
  Device^.Mappings[Device^.MappingCount].Address := Result;
  Device^.Mappings[Device^.MappingCount].Length := Length;
  Inc(Device^.MappingCount);
end;

{ crb_do_acpi_start. }
function StartByAcpi(Context: Pointer): LongInt;
var
  Device: PCrbDevice;
  Number: QWord;
  Answered: Boolean;
begin
  Device := PCrbDevice(Context);
  LockAmlInterpreter;
  Answered := EvaluateDeviceFunction(Device^.Node, CrbAcpiStartUuid, CrbAcpiStartRevision, CrbAcpiStartFunction,
    Number);
  UnlockAmlInterpreter;
  if Answered and (Number = 0) then
    Result := 0
  else
    Result := ErrorNoSuchDeviceOrAddress;
end;

procedure ReleaseCrbDevice(Device: PCrbDevice);
var
  Index: Integer;
begin
  for Index := 0 to Device^.MappingCount - 1 do
    UnmapDeviceMemory(Device^.Mappings[Index].Address, Device^.Mappings[Index].Length);
  FreeKernelMemory(Device);
end;

function ProcessorIsAmd: Boolean;
{$ifdef CPUX86_64}
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Registers);
  Result := (Registers.Ebx = $68747541) and (Registers.Edx = $69746E65) and (Registers.Ecx = $444D4163);
end;
{$else}
begin
  Result := False;
end;
{$endif}

procedure LogSetup(Device: PCrbDevice; Control: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('tpm_crb');
  DebugWrite('start method ');
  DebugWriteDecimal(Device^.Crb.StartMethod);
  DebugWrite(', control 0x');
  DebugWriteHex(Control, 1);
  if Device^.Crb.Head = nil then
    DebugWrite(' (no locality area)');
  DebugWrite(', command 0x');
  DebugWriteHex(Device^.Crb.CommandPhysical, 1);
  DebugWrite('+0x');
  DebugWriteHex(Device^.Crb.CommandBytes, 1);
  DebugWrite(', response 0x');
  DebugWriteHex(Device^.Crb.ResponsePhysical, 1);
  DebugWrite('+0x');
  DebugWriteHex(Device^.Crb.ResponseBytes, 1);
  DebugWriteLine('');
  DebugEndMessage;
end;

function ProbeTpmCrb(Platform: PPlatformDevice): Boolean;
var
  Table: PTpmTable;
  Device: PCrbDevice;
  Ranges: array[0..CrbMaximumRanges - 1] of TCrbRange;
  RangeCount, Index: Integer;
  Operations: TTpmTransportOperations;
  Status: LongInt;
  Node: PDeviceNode;
begin
  Result := False;
  if Platform^.Node = nil then
    Exit;
  Table := PTpmTable(FindAcpiTable('TPM2', 0));
  if (Table = nil) or (Table^.Header.Length < TpmTableBytes) then
  begin
    Report('[Firmware Bug]: failed to get TPM2 ACPI table');
    Exit;
  end;
  case Table^.StartMethod of
    { tpm_tis's. }
    TpmStartMethodMemoryMapped: Exit;
    TpmStartMethodArmSmc, TpmStartMethodPluton, TpmStartMethodArmFfa:
    begin
      DebugBeginMessage;
      DebugWriteTag('tpm_crb');
      DebugWrite('start method ');
      DebugWriteDecimal(Table^.StartMethod);
      DebugWriteLine(' is not supported here (Arm SMC/FF-A or Pluton)');
      DebugEndMessage;
      Exit;
    end;
  end;
  Device := PCrbDevice(AllocateZeroedKernelMemory(SizeOf(TCrbDevice)));
  if Device = nil then
    Exit;
  Device^.Node := PAmlNode(Platform^.Node);
  Device^.Crb.StartMethod := Table^.StartMethod;
  Device^.Crb.IsMsft0101 := TextIsEqual(PChar(@Platform^.HardwareId[0]), 'MSFT0101');
  Device^.Crb.Read := @ReadCrbRegister;
  Device^.Crb.Write := @WriteCrbRegister;
  Device^.Crb.AcpiStart := @StartByAcpi;
  Device^.Crb.Clock := @Clock;
  Device^.Crb.Pause := @Pause;
  Device^.Crb.Log := @LogCrb;
  Device^.Crb.Context := Device;
  RangeCount := 0;
  for Index := 0 to Platform^.Resources.MemoryCount - 1 do
  begin
    if RangeCount = CrbMaximumRanges - 1 then
    begin
      Report('TPM2 ACPI table defines too many memory resources');
      Break;
    end;
    Ranges[RangeCount].Start := Platform^.Resources.Memory[Index].Start;
    Ranges[RangeCount].Length := Platform^.Resources.Memory[Index].Length;
    Inc(RangeCount);
  end;
  Status := SetUpCrb(Device^.Crb, @Ranges[0], RangeCount, Table^.ControlAddress, @MapCrbRange);
  if Status <> 0 then
  begin
    LogCrb(nil, 'the command response buffer could not be set up:', True, Status);
    ReleaseCrbDevice(Device);
    Exit;
  end;
  LogSetup(Device, Table^.ControlAddress);
  GetCrbOperations(Operations);
  Node := PDeviceNode(Platform^.DeviceNode);
  if ProcessorIsAmd then
    Report('Disabling hwrng');
  Device^.Chip := RegisterTpmChip(Node, 'tpm_crb', Operations, @Device^.Crb, ProcessorIsAmd, Status);
  if Device^.Chip = nil then
  begin
    LogCrb(nil, 'the TPM did not start:', True, Status);
    ReleaseCrbDevice(Device);
    Exit;
  end;
  if Node <> nil then
    Node^.DriverContext := Device;
  Result := True;
end;

function StopTpmCrb(Platform: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PCrbDevice;
begin
  Result := True;
  if (Node = nil) or (Node^.DriverContext = nil) then
    Exit;
  Device := PCrbDevice(Node^.DriverContext);
  UnregisterTpmChip(Device^.Chip, Reason = DeviceStopShutdown);
  Device^.Chip := nil;
end;

procedure RemoveTpmCrb(Platform: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.DriverContext <> nil) then
  begin
    ReleaseCrbDevice(PCrbDevice(Node^.DriverContext));
    Node^.DriverContext := nil;
  end;
end;

const
  TpmCrbIds: array[0..1] of PChar = ('MSFT0101', nil);
  TpmCrbDriver: TPlatformDriver = (Name: 'tpm_crb'; Ids: @TpmCrbIds[0]; Probe: @ProbeTpmCrb);

procedure RegisterTpmCrbDriver;
begin
  RegisterAcpiPlatformDriver(TpmCrbDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(TpmCrbDriver, @StopTpmCrb, @RemoveTpmCrb, nil, nil);
end;

end.
