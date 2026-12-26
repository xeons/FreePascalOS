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
  UEFI capsules handed to the firmware (Linux 7.3.7's
  drivers/firmware/efi/capsule.c, and efi_reboot in reboot.c with x86's
  native_machine_emergency_restart for a capsule that waits for the
  reset).

  CapsuleSupported asks QueryCapsuleCapabilities about a header made
  of the capsule's GUID and flags (only PERSIST_ACROSS_RESET and
  POPULATE_SYSTEM_TABLE are allowed): the reset it needs, and whether
  the capsule fits. UpdateCapsule builds the block descriptor list over
  the capsule's pages (255 descriptors and a continuation per page, the
  last continuation zero; cleaned from the data cache on AArch64, where
  the firmware cannot do it) and calls UpdateCapsule with it, refused
  when an earlier capsule needs a different reset or the machine is
  already restarting (StopCapsules, before the shutdown). A capsule the
  firmware took makes CapsulePending True with its reset, and the
  restart goes through the firmware's ResetSystem with that reset
  (ResetForPendingCapsule) before any other way.

  Errors are efi_status_to_err's: EFI_INVALID_PARAMETER EINVAL,
  OUT_OF_RESOURCES ENOSPC, DEVICE_ERROR EIO, WRITE_PROTECTED EROFS,
  SECURITY_VIOLATION EACCES, NOT_FOUND ENOENT, ABORTED EINTR, anything
  else EINVAL.
}
unit Firmware.Capsules;

{$mode objfpc}
{$pointermath on}

interface

type
  { EFI_CAPSULE_HEADER. }
  TCapsuleHeader = packed record
    Guid: array[0..15] of Byte;
    HeaderSize: LongWord;
    Flags: LongWord;
    ImageSize: LongWord;
  end;
  PCapsuleHeader = ^TCapsuleHeader;

{ Once, at startup. }
procedure InitializeCapsules;
{ efi_capsule_pending: True once the firmware took a capsule; ResetType
  is the reset it needs. }
function CapsulePending(out ResetType: LongInt): Boolean;
{ efi_capsule_supported: ErrorNone, or an Abi error. }
function CapsuleSupported(const Guid; Flags: LongWord; Size: QWord; out ResetType: LongInt): LongInt;
{ efi_capsule_update: Capsule is the whole capsule at consecutive
  kernel addresses, Pages the physical address of each of its pages. }
function UpdateCapsule(Capsule: PCapsuleHeader; Pages: PQWord): LongInt;
{ capsule_reboot_notify: the machine is going down. }
procedure StopCapsules;
{ efi_reboot with a capsule pending: the firmware's ResetSystem with
  the capsule's reset. Returns if no capsule is pending or the reset
  did not happen. }
procedure ResetForPendingCapsule;

implementation

uses
  Abi.SystemCalls,
  Boot.FirmwareResources,
  Runtime.Memory,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Kernel.Mutex,
  Hal.DmaCoherency,
  Firmware.Arch.UefiCallTypes,
  Firmware.CapsuleBlocks,
  Firmware.UefiRuntime,
  Debug.Output;

const
  PageBytes = 4096;
  SupportedFlags = CapsulePersistAcrossReset or CapsulePopulateSystemTable;

  ResetNames: array[0..3] of PChar = ('cold', 'warm', 'shutdown', 'platform');

var
  Pending: Boolean;
  Stopped: Boolean;
  PendingResetType: LongInt = -1;
  CapsuleMutex: TMutex;

procedure InitializeCapsules;
begin
  InitializeMutex(CapsuleMutex);
end;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('efi');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function StatusToError(Status: TUefiStatus): LongInt;
begin
  if Status = UefiSuccess then
    Result := ErrorNone
  else if Status = UefiInvalidParameter then
    Result := ErrorInvalidArgument
  else if Status = UefiOutOfResources then
    Result := ErrorNoSpace
  else if Status = UefiDeviceError then
    Result := ErrorIo
  else if Status = UefiWriteProtected then
    Result := ErrorReadOnly
  else if Status = UefiSecurityViolation then
    Result := ErrorAccessDenied
  else if Status = UefiNotFound then
    Result := ErrorNotFound
  else if Status = UefiAborted then
    Result := ErrorInterrupted
  else
    Result := ErrorInvalidArgument;
end;

function CapsulePending(out ResetType: LongInt): Boolean;
begin
  ResetType := PendingResetType;
  Result := Pending;
end;

function CapsuleSupported(const Guid; Flags: LongWord; Size: QWord; out ResetType: LongInt): LongInt;
var
  Header: TCapsuleHeader;
  Headers: array[0..0] of Pointer;
  MaximumSize: QWord;
  Reset: LongWord;
  Status: TUefiStatus;
begin
  ResetType := 0;
  if (Flags and not LongWord(SupportedFlags)) <> 0 then
    Exit(ErrorInvalidArgument);
  ZeroMemory(@Header, SizeOf(Header));
  Header.HeaderSize := SizeOf(Header);
  Header.ImageSize := SizeOf(Header);
  CopyMemory(@Header.Guid[0], @Guid, SizeOf(Header.Guid));
  Header.Flags := Flags;
  Headers[0] := @Header;
  Status := CallUefiQueryCapsuleCapabilities(@Headers[0], 1, MaximumSize, Reset);
  ResetType := LongInt(Reset);
  if Status <> UefiSuccess then
    Exit(StatusToError(Status));
  if Size > MaximumSize then
    Exit(ErrorNoSpace);
  Result := ErrorNone;
end;

{ efi_capsule_update_locked. }
function UpdateLocked(Capsule: PCapsuleHeader; FirstList: QWord; Reset: LongInt): LongInt;
var
  Headers: array[0..0] of Pointer;
  Status: TUefiStatus;
begin
  if (PendingResetType >= 0) and (PendingResetType <> Reset) then
  begin
    DebugBeginMessage;
    DebugWriteTag('efi');
    DebugWrite('Conflicting capsule reset type ');
    DebugWriteSignedDecimal(Reset);
    DebugWrite(' (');
    DebugWriteSignedDecimal(PendingResetType);
    DebugWriteLine(').');
    DebugEndMessage;
    Exit(ErrorInvalidArgument);
  end;
  if Stopped then
  begin
    Report('Capsule update raced with reboot, aborting.');
    Exit(ErrorInvalidArgument);
  end;
  Headers[0] := Capsule;
  Status := CallUefiUpdateCapsule(@Headers[0], 1, FirstList);
  if Status = UefiSuccess then
  begin
    Pending := True;
    PendingResetType := Reset;
  end;
  Result := StatusToError(Status);
end;

function UpdateCapsule(Capsule: PCapsuleHeader; Pages: PQWord): LongInt;
var
  ListCount, ListIndex: QWord;
  Lists: PQWord;
  Mapped: PPointer;
  Reset: LongInt;
begin
  Result := CapsuleSupported(Capsule^.Guid, Capsule^.Flags, Capsule^.ImageSize, Reset);
  if Result <> ErrorNone then
    Exit;
  ListCount := CapsuleBlockListCount(Capsule^.ImageSize);
  Lists := AllocateZeroedKernelMemory(ListCount * SizeOf(QWord));
  Mapped := AllocateZeroedKernelMemory(ListCount * SizeOf(Pointer));
  if (Lists = nil) or (Mapped = nil) then
  begin
    FreeKernelMemory(Lists);
    FreeKernelMemory(Mapped);
    Exit(ErrorOutOfMemory);
  end;
  ListIndex := 0;
  while (ListIndex < ListCount) and (Result = ErrorNone) do
  begin
    Lists[ListIndex] := AllocateZeroedPhysicalPage(PageUsageGeneral);
    if Lists[ListIndex] = 0 then
      Result := ErrorOutOfMemory
    else
      Mapped[ListIndex] := PhysicalToVirtual(Lists[ListIndex]);
    Inc(ListIndex);
  end;
  if Result = ErrorNone then
  begin
    FillCapsuleBlockLists(Pages, Capsule^.ImageSize, Mapped, Lists, ListCount);
    { On AArch64 the firmware cannot clean the lists from the cache by
      their physical addresses (efi_capsule_flush_cache_range). }
    for ListIndex := 0 to ListCount - 1 do { unsigned-loop: ListCount >= 1 (ImageSize >= the header) }
      CleanDataCacheForDevice(Mapped[ListIndex], PageBytes);
    AcquireMutex(CapsuleMutex);
    Result := UpdateLocked(Capsule, Lists[0], Reset);
    ReleaseMutex(CapsuleMutex);
  end;
  { The firmware keeps the lists of a capsule it took. }
  if Result <> ErrorNone then
    for ListIndex := 0 to ListCount - 1 do { unsigned-loop: ListCount >= 1 }
      if Lists[ListIndex] <> 0 then
        FreePhysicalPage(Lists[ListIndex]);
  FreeKernelMemory(Lists);
  FreeKernelMemory(Mapped);
end;

procedure StopCapsules;
begin
  AcquireMutex(CapsuleMutex);
  Stopped := True;
  ReleaseMutex(CapsuleMutex);
end;

procedure ResetForPendingCapsule;
var
  Mode: LongInt;
  CapsuleMode: LongInt;
begin
  if not CapsulePending(CapsuleMode) then
    Exit;
  Report('EFI capsule is pending, forcing EFI reboot.');
  if not UefiRuntimeSupports(RuntimeSupportedResetSystem) then
    Exit;
  { reboot_mode is cold here: no reboot= option. }
  Mode := UefiResetCold;
  if Mode <> CapsuleMode then
  begin
    DebugBeginMessage;
    DebugWriteTag('efi');
    DebugWrite(ResetNames[Mode]);
    DebugWrite(' reset requested but pending capsule update requires ');
    DebugWrite(ResetNames[CapsuleMode and 3]);
    DebugWrite(' reset... Performing ');
    DebugWrite(ResetNames[CapsuleMode and 3]);
    DebugWriteLine(' reset.');
    DebugEndMessage;
    Mode := CapsuleMode;
  end;
  CallUefiResetSystem(LongWord(Mode));
end;

end.
