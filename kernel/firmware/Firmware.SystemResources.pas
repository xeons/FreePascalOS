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
  The firmware's ESRT, the firmware components a capsule can update
  (Linux 7.3.7's drivers/firmware/efi/esrt.c): the loader checked it as
  efi_esrt_init does and copied it (Boot.FirmwareResources); here the
  check's message is given ("esrt: ..."), the copy is kept in kernel
  memory before the boot data pages are reused, and its entries are
  read for /dev/esrt (Drivers.FirmwareUpdateDevices).
}
unit Firmware.SystemResources;

{$mode objfpc}
{$pointermath on}

interface

uses
  Boot.Information,
  Boot.FirmwareResources;

procedure InitializeSystemResources(const BootInformation: TBootInformation);
{ The table's header, or nil without one. }
function SystemResourceTable: PEsrtHeader;
{ Entry Index (from 0), or nil past the last. }
function SystemResourceEntry(Index: LongWord): PEsrtEntry;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.KernelHeap,
  Debug.Output;

var
  Table: PEsrtHeader;

procedure Report(Text: PChar; Value: QWord; HasValue: Boolean; Tail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('esrt');
  DebugWrite(Text);
  if HasValue then
    DebugWriteDecimal(Value);
  DebugWriteLine(Tail);
  DebugEndMessage;
end;

procedure InitializeSystemResources(const BootInformation: TBootInformation);
var
  Copy: Pointer;
begin
  Table := nil;
  case BootInformation.EsrtState of
    EsrtStateAbsent:
      Exit;
    EsrtStateNotInMemoryMap:
      Report('ESRT header is not in the memory map.', 0, False, '');
    EsrtStateHeaderDoesNotFit:
      Report('ESRT header doesn''t fit on single memory map entry. (size: 16 max: ', BootInformation.EsrtDetail,
        True, ')');
    EsrtStateUnsupportedVersion:
      Report('Unsupported ESRT version ', BootInformation.EsrtDetail, True, '.');
    EsrtStateOnlyHeader:
      Report('ESRT memory map entry can only hold the header. (max: ', BootInformation.EsrtDetail, True,
        ' size: 40)');
    EsrtStateTooManyEntries:
      Report('ESRT says fw_resource_count has very large value ', BootInformation.EsrtDetail, True, '.');
    EsrtStateEntriesDoNotFit:
      Report('ESRT does not fit on single memory map entry (size: 16 max: ', BootInformation.EsrtDetail, True, ')');
    EsrtStateCopyFailed:
      Report('the loader had no memory for the ESRT''s copy', 0, False, '');
    EsrtStateCopied:
      begin
        DebugBeginMessage;
        DebugWriteTag('esrt');
        DebugWrite('Reserving ESRT space from ');
        DebugWriteAddress(BootInformation.EsrtOriginal);
        DebugWrite(' to ');
        DebugWriteAddress(BootInformation.EsrtOriginal + BootInformation.EsrtSize);
        DebugWriteLine('.');
        DebugEndMessage;
        if (BootInformation.EsrtSize < SizeOf(TEsrtHeader)) or (BootInformation.EsrtCopy = 0) then
          Exit;
        Copy := AllocateKernelMemory(BootInformation.EsrtSize);
        if Copy = nil then
          Exit;
        CopyMemory(Copy, PhysicalToVirtual(BootInformation.EsrtCopy), BootInformation.EsrtSize);
        Table := PEsrtHeader(Copy);
        Report('', Table^.ResourceCount, True, ' firmware resources');
      end;
  end;
end;

function SystemResourceTable: PEsrtHeader;
begin
  Result := Table;
end;

function SystemResourceEntry(Index: LongWord): PEsrtEntry;
begin
  if (Table = nil) or (Index >= Table^.ResourceCount) then
    Exit(nil);
  Result := PEsrtEntry(PByte(Table) + SizeOf(TEsrtHeader)) + Index;
end;

end.
