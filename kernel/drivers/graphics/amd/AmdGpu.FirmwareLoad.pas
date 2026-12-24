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
  The AMD driver's firmware files (docs/architecture/amd-graphics.md, "Firmware: the PSP
  loads it"): which file each chip needs for each part (linux-firmware's
  names, as Linux's MODULE_FIRMWARE lines request them; the generation
  and the IP versions pick them: AmdGpu.FirmwareNames) and reading one from
  /lib/firmware with Io.Firmware, waiting on the bring-up thread until it
  arrives (at most 30 seconds: the system volume may still be mounting),
  its common header checked.
}
unit AmdGpu.FirmwareLoad;

{$mode objfpc}

interface

uses
  AmdGpu.Device,
  AmdGpu.FirmwareFiles,
  AmdGpu.FirmwareNames;

type
  TAmdFirmwareFile = record
    Data: PByte;
    Bytes: LongWord;
    Header: TAmdFirmwareHeader;
  end;

{ The file's name under /lib/firmware for this GPU; False when its
  generation has none for Part (Navi 3x and 4x have no CE; Navi 2x no
  MES). }
function AmdFirmwareName(Gpu: PAmdGpu; Part: TAmdFirmwarePart; out Name: TAmdFirmwareName): Boolean;

{ Reads and checks it; False, logged, when it is missing or damaged. }
function LoadAmdFirmware(Gpu: PAmdGpu; Part: TAmdFirmwarePart; out FirmwareFile: TAmdFirmwareFile): Boolean;
procedure ReleaseAmdFirmware(var FirmwareFile: TAmdFirmwareFile);

implementation

uses
  Kernel.Threads,
  Kernel.Events,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.Firmware,
  Debug.Output,
  AmdGpu.Log;

const
  ArrivalTimeoutMilliseconds = 30000;

type
  TArrival = record
    { The request keeps pointing at the name until it is answered. }
    Name: TAmdFirmwareName;
    Done: TEvent;
    Data: PByte;
    Size: QWord;
  end;
  PArrival = ^TArrival;

procedure Arrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Arrival: PArrival;
begin
  Arrival := PArrival(Context);
  Arrival^.Data := Data;
  Arrival^.Size := Size;
  SignalEvent(Arrival^.Done);
end;

function AmdFirmwareName(Gpu: PAmdGpu; Part: TAmdFirmwarePart; out Name: TAmdFirmwareName): Boolean;
var
  Chip: TAmdFirmwareChip;
begin
  Chip.Generation := Gpu^.Generation;
  Chip.GcVersion := Gpu^.GcVersion;
  Chip.Mp0Version := Gpu^.Mp0Version;
  Chip.Mp1Version := Gpu^.Mp1Version;
  Chip.DcnVersion := Gpu^.DcnVersion;
  Chip.SdmaVersion := Gpu^.SdmaVersion;
  Chip.VcnVersion := Gpu^.VcnVersion;
  Result := MakeAmdFirmwareName(Chip, Part, Name);
end;

function LoadAmdFirmware(Gpu: PAmdGpu; Part: TAmdFirmwarePart; out FirmwareFile: TAmdFirmwareFile): Boolean;
var
  Name: PChar;
  Arrival: PArrival;
  Checked: TAmdFirmwareResult;
begin
  Result := False;
  FirmwareFile.Data := nil;
  FirmwareFile.Bytes := 0;
  { On the heap: if the wait gives up, the late answer still has
    somewhere to land, and the request its name (it is then let go of,
    never freed). }
  Arrival := AllocateZeroedKernelMemory(SizeOf(TArrival));
  if Arrival = nil then
    Exit;
  if not AmdFirmwareName(Gpu, Part, Arrival^.Name) then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('no firmware file for the ');
    DebugWrite(AmdFirmwarePartName(Part));
    DebugWriteLine(' on this chip');
    AmdLogEnd;
    FreeKernelMemory(Arrival);
    Exit;
  end;
  Name := @Arrival^.Name[0];
  InitializeEvent(Arrival^.Done, EventKindNotification, False);
  RequestFirmware(Name, @Arrived, Arrival);
  if WaitForEventWithOptions(Arrival^.Done, ArrivalTimeoutMilliseconds, False) <> WaitSignaled then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('/lib/firmware/');
    DebugWrite(Name);
    DebugWriteLine(' did not arrive in 30 s (no system volume?)');
    AmdLogEnd;
    { The late answer's landing place outlives the driver: the kernel's. }
    SetKernelMemoryOwner(Arrival, LedgerOwnerKernel);
    Exit;
  end;
  if Arrival^.Data = nil then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('/lib/firmware/');
    DebugWrite(Name);
    DebugWriteLine(' is missing: make system-disk installs it when ~/Downloads/sources/linux-firmware has it');
    AmdLogEnd;
    FreeKernelMemory(Arrival);
    Exit;
  end;
  FirmwareFile.Data := Arrival^.Data;
  FirmwareFile.Bytes := Arrival^.Size;
  Checked := ParseAmdFirmwareHeader(FirmwareFile.Data, FirmwareFile.Bytes, FirmwareFile.Header);
  if Checked <> FirmwareParsed then
  begin
    AmdLogBegin(Gpu);
    DebugWrite(Name);
    DebugWrite(' is refused: ');
    DebugWriteLine(AmdFirmwareResultText(Checked));
    AmdLogEnd;
    ReleaseAmdFirmware(FirmwareFile);
    FreeKernelMemory(Arrival);
    Exit;
  end;
  AmdLogBegin(Gpu);
  DebugWrite(Name);
  DebugWrite(': header v');
  DebugWriteDecimal(FirmwareFile.Header.HeaderVersionMajor);
  DebugWrite('.');
  DebugWriteDecimal(FirmwareFile.Header.HeaderVersionMinor);
  DebugWrite(', IP ');
  DebugWriteDecimal(FirmwareFile.Header.IpVersionMajor);
  DebugWrite('.');
  DebugWriteDecimal(FirmwareFile.Header.IpVersionMinor);
  DebugWrite(', version 0x');
  DebugWriteHex(FirmwareFile.Header.FirmwareVersion, 1);
  DebugWrite(', ');
  DebugWriteDecimal(FirmwareFile.Header.CodeBytes);
  DebugWriteLine(' bytes of code');
  AmdLogEnd;
  FreeKernelMemory(Arrival);
  Result := True;
end;

procedure ReleaseAmdFirmware(var FirmwareFile: TAmdFirmwareFile);
begin
  if FirmwareFile.Data <> nil then
    FreeKernelMemory(FirmwareFile.Data);
  FirmwareFile.Data := nil;
  FirmwareFile.Bytes := 0;
end;

end.
