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
  Taking device memory away from the programs that map it, as Linux's
  drm_dev_unplug does with unmap_mapping_range and TTM's fault handler
  with its dummy page (ttm_bo_vm_dummy_page) once the device is gone.

  A program maps a device's memory (a display's framebuffer, a graphics
  buffer in video memory) with CallMapHandle into a device region
  (Processes.MappingCalls): the pages are the device's, unreferenced,
  and the program may keep the mapping after the device's driver has
  stopped, when that memory is freed (a framebuffer in ordinary memory)
  or given to the next driver. RedirectDeviceMappings points every such
  page of every program at one page of the caller's instead, in the same
  place and with the same access: the program goes on reading and
  writing without a fault, into a page nobody shows, and nothing it does
  reaches the old memory. Unmapping each old page invalidates its
  translation on every processor first.

  A device mapping being made (the driver asked which memory, then the
  pages mapped) holds the mapping lock shared from the driver's answer
  to the last page; a redirection holds it exclusively, so a mapping is
  either made before it (and redirected) or asks the driver after it
  (which, stopping, refuses).

  Pages mapped from ordinary memory a mapping references (a graphics
  buffer's pages, a section's) are not device regions: they stay the
  program's until it unmaps them.
}
unit Processes.DeviceMappings;

{$mode objfpc}

interface

uses
  Memory.Layout;

{ Every program's device mapping of a page in [Physical, Physical +
  Length) maps Replacement (one page, which the caller keeps for good)
  instead. Returns how many pages were redirected. Passive level. }
function RedirectDeviceMappings(Physical, Length: QWord; Replacement: TPhysicalAddress): QWord;

{ At start (Processes.Process). }
procedure InitializeDeviceMappings;
{ Around asking a driver for its memory and mapping it (CallMapHandle):
  no redirection runs in between. Passive level. }
procedure BeginDeviceMapping;
procedure EndDeviceMapping;
{ Waits until no device mapping is being made (one asked of a driver
  before it closed its doors is in place after this). Passive level. }
procedure WaitForDeviceMappings;

implementation

uses
  Kernel.SharedLocks,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Memory.Arch.PageTables,
  Processes.UserRegions,
  Processes.RegionTree,
  Processes.AddressSpace,
  Processes.Process;

var
  MappingLock: TSharedLock;

procedure InitializeDeviceMappings;
begin
  InitializeSharedLock(MappingLock);
end;

procedure BeginDeviceMapping;
begin
  AcquireSharedLockShared(MappingLock);
end;

procedure EndDeviceMapping;
begin
  ReleaseSharedLock(MappingLock);
end;

procedure WaitForDeviceMappings;
begin
  AcquireSharedLockExclusive(MappingLock);
  ReleaseSharedLock(MappingLock);
end;

type
  PRedirection = ^TRedirection;
  TRedirection = record
    First: QWord;
    Limit: QWord;
    Replacement: TPhysicalAddress;
    Space: PAddressSpace;
    Redirected: QWord;
  end;

procedure RedirectRegion(Region: PUserRegion; Context: Pointer);
var
  Redirection: PRedirection;
  Offset: QWord;
  Physical: TPhysicalAddress;
  Mapping: LongWord;
begin
  Redirection := PRedirection(Context);
  if Region^.Kind <> RegionKindDevice then
    Exit;
  { The replacement is ordinary memory: cached, and marked as device
    memory so taking the mapping down never frees it. }
  Mapping := MappingUser or MappingDevice;
  if (Region^.Attributes and RegionWritable) <> 0 then
    Mapping := Mapping or MappingWritable;
  Offset := 0;
  while Offset < Region^.Length do
  begin
    if TranslateInAddressSpace(Redirection^.Space^.Root, Region^.Start + Offset, Physical) and
       (Physical >= Redirection^.First) and (Physical < Redirection^.Limit) then
    begin
      UnmapPageInAddressSpace(Redirection^.Space^.Root, Region^.Start + Offset);
      if MapPageInAddressSpace(Redirection^.Space^.Root, Region^.Start + Offset, Redirection^.Replacement, Mapping) then
        Inc(Redirection^.Redirected);
    end;
    Offset := Offset + PageSize;
  end;
end;

procedure RedirectProcess(Process: PProcess; Context: Pointer);
var
  Redirection: PRedirection;
  Space: PAddressSpace;
  PreviousLevel: TPriorityLevel;
begin
  Redirection := PRedirection(Context);
  Space := Process^.AddressSpace;
  if Space = nil then
    Exit;
  Redirection^.Space := Space;
  PreviousLevel := AcquireSpinLock(Space^.Lock);
  VisitRegions(Space^.Regions, @RedirectRegion, Redirection);
  ReleaseSpinLock(Space^.Lock, PreviousLevel);
end;

function RedirectDeviceMappings(Physical, Length: QWord; Replacement: TPhysicalAddress): QWord;
var
  Redirection: TRedirection;
begin
  Result := 0;
  if (Length = 0) or (Replacement = 0) then
    Exit;
  Redirection.First := RoundDownToPage(Physical);
  Redirection.Limit := Physical + Length;
  Redirection.Replacement := Replacement;
  Redirection.Space := nil;
  Redirection.Redirected := 0;
  AcquireSharedLockExclusive(MappingLock);
  LockProcessRegistryShared;
  VisitRunningProcessesLocked(@RedirectProcess, @Redirection);
  UnlockProcessRegistry;
  ReleaseSharedLock(MappingLock);
  Result := Redirection.Redirected;
end;

end.
