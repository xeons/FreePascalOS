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
  tpm_tis's ACPI and PNP binding (Linux 7.3.7's tpm_tis.c): MSFT0101
  when the TPM2 table's start method is 6 (memory-mapped FIFO; any other
  is tpm_crb's, and a missing or short table is "[Firmware Bug]: failed
  to get TPM2 ACPI table", as check_acpi_tpm2), and the TPM 1.2-era ids
  PNP0C31, ATM1200, IFX0102, BCM0101, BCM0102, NSC1200 and ICO0102
  without a table check. The first memory range holds the registers
  (5000h bytes at FED40000h on PCs); INTC0102 turns the iTPM workaround
  on. Interrupts stay off, as tpm_tis's "interrupts" option is false
  by default. The core is Drivers.TpmTis, the chip Drivers.TpmChips;
  only TPM 2.0 chips are driven (tpm2_probe's tag; a TPM 1.2 is
  declined with a message). Resume starts and stops the chip before
  commands go through again (tpm_tis_resume); removal unregisters the
  chip and clears the interrupt enable (tpm_tis_plat_remove).
}
unit Drivers.TpmTisAcpi;

{$mode objfpc}

interface

procedure RegisterTpmTisDriver;

implementation

uses
  Abi.SystemCalls,
  Firmware.Acpi,
  Firmware.TpmCommands,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Clock,
  Kernel.Scheduler,
  Runtime.Atomic,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Drivers.TpmTransport,
  Drivers.TpmTis,
  Drivers.TpmChips,
  Debug.Output;

const
  TpmTableBytes = 52;
  StartMethodMemoryMapped = 6;

type
  TTpmTable = packed record
    Header: TAcpiTableHeader;
    PlatformClass: Word;
    Reserved: Word;
    ControlAddress: QWord;
    StartMethod: LongWord;
  end;
  PTpmTable = ^TTpmTable;

  PTisDevice = ^TTisDevice;
  TTisDevice = record
    Tis: TTpmTis;
    Registers: PByte;
    RegisterBytes: QWord;
    Chip: PTpmChip;
  end;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('tpm_tis');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure LogTis(Context: Pointer; Text: PChar; HasNumber: Boolean; Number: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('tpm_tis');
  DebugWrite(Text);
  if HasNumber then
  begin
    DebugWrite(' ');
    DebugWriteSignedDecimal(Number);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function ReadByte(Context: Pointer; Offset: LongWord): Byte;
begin
  Result := PByte(PTisDevice(Context)^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function ReadWord(Context: Pointer; Offset: LongWord): Word;
begin
  Result := PWord(PTisDevice(Context)^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function ReadLongWord(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := PLongWord(PTisDevice(Context)^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteByte(Context: Pointer; Offset: LongWord; Value: Byte);
begin
  FullMemoryBarrier;
  PByte(PTisDevice(Context)^.Registers + Offset)^ := Value;
  FullMemoryBarrier;
end;

procedure WriteLongWord(Context: Pointer; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(PTisDevice(Context)^.Registers + Offset)^ := Value;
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

{ check_acpi_tpm2: True when tpm_tis takes an MSFT0101. }
function TableSaysTis: Boolean;
var
  Table: PTpmTable;
begin
  Table := PTpmTable(FindAcpiTable('TPM2', 0));
  if (Table = nil) or (Table^.Header.Length < TpmTableBytes) then
  begin
    Report('[Firmware Bug]: failed to get TPM2 ACPI table');
    Exit(False);
  end;
  Result := Table^.StartMethod = StartMethodMemoryMapped;
end;

procedure ReleaseTisDevice(Device: PTisDevice);
begin
  if Device^.Registers <> nil then
    UnmapDeviceMemory(Device^.Registers, Device^.RegisterBytes);
  FreeKernelMemory(Device);
end;

procedure LogChipFound(Device: PTisDevice);
begin
  { "%s TPM (vendor-id 0x%X, device-id 0x%X, rev-id %d)". }
  DebugBeginMessage;
  DebugWriteTag('tpm_tis');
  if Device^.Tis.IsTpm2 then
    DebugWrite('2.0')
  else
    DebugWrite('1.2');
  DebugWrite(' TPM (vendor-id 0x');
  DebugWriteHex(Device^.Tis.DeviceVendor and $FFFF, 1);
  DebugWrite(', device-id 0x');
  DebugWriteHex(Device^.Tis.DeviceVendor shr 16, 1);
  DebugWrite(', rev-id ');
  DebugWriteDecimal(Device^.Tis.Revision);
  DebugWriteLine(')');
  DebugEndMessage;
end;

procedure LogInitFailed(Device: PTisDevice; Status: LongInt);
begin
  DebugBeginMessage;
  DebugWriteTag('tpm_tis');
  DebugWrite('TPM vid 0x');
  DebugWriteHex(Device^.Tis.DeviceVendor and $FFFF, 1);
  DebugWrite(', did 0x');
  DebugWriteHex(Device^.Tis.DeviceVendor shr 16, 1);
  DebugWrite(' init failed with error ');
  DebugWriteSignedDecimal(Status);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ tpm_tis_core_init's first part over a scratch transport. }
function SetUp(Device: PTisDevice): LongInt;
var
  Scratch: PTpmTransport;
  Operations: TTpmTransportOperations;
begin
  Scratch := PTpmTransport(AllocateZeroedKernelMemory(SizeOf(TTpmTransport)));
  if Scratch = nil then
    Exit(TpmErrorNoMemory);
  GetTisOperations(Operations);
  InitializeTpmTransport(Scratch^, Operations, @Device^.Tis, @Clock, @Pause, @LogTis);
  Result := SetUpTpmTis(Device^.Tis, Scratch^);
  FreeKernelMemory(Scratch);
end;

function ProbeTpmTis(Platform: PPlatformDevice): Boolean;
var
  Device: PTisDevice;
  Operations: TTpmTransportOperations;
  Status: LongInt;
  Node: PDeviceNode;
begin
  Result := False;
  Node := nil;
  if Platform^.Node = nil then
    Exit;
  if PlatformDeviceHasId(Platform, 'MSFT0101') and not TableSaysTis then
    Exit;
  Device := PTisDevice(AllocateZeroedKernelMemory(SizeOf(TTisDevice)));
  if Device = nil then
    Exit;
  Device^.Registers := PByte(MapPlatformMemory(Platform, 0, Device^.RegisterBytes));
  if Device^.Registers = nil then
  begin
    Report('no memory resource defined');
    ReleaseTisDevice(Device);
    Exit;
  end;
  Device^.Tis.Read8 := @ReadByte;
  Device^.Tis.Read16 := @ReadWord;
  Device^.Tis.Read32 := @ReadLongWord;
  Device^.Tis.Write8 := @WriteByte;
  Device^.Tis.Write32 := @WriteLongWord;
  Device^.Tis.Clock := @Clock;
  Device^.Tis.Pause := @Pause;
  Device^.Tis.Log := @LogTis;
  Device^.Tis.Context := Device;
  Device^.Tis.ItpmWorkaround := PlatformDeviceHasId(Platform, 'INTC0102');
  Status := SetUp(Device);
  if Status = 0 then
  begin
    LogChipFound(Device);
    if not Device^.Tis.IsTpm2 then
    begin
      Report('TPM 1.2 is not driven');
      RemoveTpmTis(Device^.Tis);
      ReleaseTisDevice(Device);
      Exit;
    end;
    GetTisOperations(Operations);
    Node := PDeviceNode(Platform^.DeviceNode);
    Device^.Chip := RegisterTpmChip(Node, 'tpm_tis', Operations, @Device^.Tis, False, Status);
  end;
  if Device^.Chip = nil then
  begin
    LogInitFailed(Device, Status);
    RemoveTpmTis(Device^.Tis);
    ReleaseTisDevice(Device);
    Exit;
  end;
  SetTpmChipStartOnResume(Device^.Chip, True);
  if Node <> nil then
    Node^.DriverContext := Device;
  Result := True;
end;

function StopTpmTis(Platform: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PTisDevice;
begin
  Result := True;
  if (Node = nil) or (Node^.DriverContext = nil) then
    Exit;
  Device := PTisDevice(Node^.DriverContext);
  UnregisterTpmChip(Device^.Chip);
  Device^.Chip := nil;
  RemoveTpmTis(Device^.Tis);
end;

procedure RemoveTpmTisNode(Platform: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.DriverContext <> nil) then
  begin
    ReleaseTisDevice(PTisDevice(Node^.DriverContext));
    Node^.DriverContext := nil;
  end;
end;

const
  TpmTisIds: array[0..8] of PChar = ('MSFT0101', 'PNP0C31', 'ATM1200', 'IFX0102', 'BCM0101', 'BCM0102', 'NSC1200',
    'ICO0102', nil);
  TpmTisDriver: TPlatformDriver = (Name: 'tpm_tis'; Ids: @TpmTisIds[0]; Probe: @ProbeTpmTis);

procedure RegisterTpmTisDriver;
begin
  RegisterAcpiPlatformDriver(TpmTisDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(TpmTisDriver, @StopTpmTis, @RemoveTpmTisNode, nil, nil);
end;

end.
