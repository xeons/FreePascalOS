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
  The firmware's UEFI runtime services after boot: the variable
  services (GetVariable, GetNextVariableName, SetVariable), for
  Firmware.UefiVariables; ResetSystem, UpdateCapsule and
  QueryCapsuleCapabilities for capsule updates (Firmware.Capsules),
  each only where the firmware's EFI_RT_PROPERTIES_TABLE says it has it
  (efi_rt_services_supported) and, for the capsule services, the table
  is UEFI 2.0 or later (Linux 7.3.7's runtime-wrappers.c).

  The loader never calls SetVirtualAddressMap, so the services keep
  their physical addresses and are called through a 1:1 mapping: an
  address space of their own whose lower half maps every range the
  memory map marked for runtime use (code read-only and executable,
  data writable, device registers such as the variable store's flash
  uncached) at the same virtual address, and whose upper half is the
  kernel's. A call switches to it and back. Nothing else ever runs in
  it, so the low addresses do not clash with any process's, and no
  page of the firmware is reachable from user mode.

  The calls are serialized (one mutex) and run at DispatchLevel with
  interrupts disabled on the calling thread's kernel stack, with the processor's floating point state saved and the state
  the firmware expects (x87 control word 037Fh and MXCSR 1F80h on
  x86-64, FPCR zero on AArch64) loaded for the call; the thread's state
  comes back afterwards. On AArch64 the firmware's pages are mapped
  not-global under the address space's own ASID.

  Without runtime services (a device tree boot, a table that fails its
  signature, nothing to map) UefiRuntimeIsAvailable is False.
}
unit Firmware.UefiRuntime;

{$mode objfpc}

interface

uses
  Boot.Information,
  Boot.FirmwareResources,
  Firmware.Arch.UefiCallTypes;

const
  UefiSuccess = 0;
  UefiErrorBit = QWord($8000000000000000);
  UefiInvalidParameter = UefiErrorBit or 2;
  UefiUnsupported = UefiErrorBit or 3;
  UefiBadBufferSize = UefiErrorBit or 4;
  UefiBufferTooSmall = UefiErrorBit or 5;
  UefiNotReady = UefiErrorBit or 6;
  UefiDeviceError = UefiErrorBit or 7;
  UefiWriteProtected = UefiErrorBit or 8;
  UefiOutOfResources = UefiErrorBit or 9;
  UefiNotFound = UefiErrorBit or 14;
  UefiAccessDenied = UefiErrorBit or 15;
  UefiAborted = UefiErrorBit or 21;
  UefiSecurityViolation = UefiErrorBit or 26;

  { EFI_RESET_TYPE. }
  UefiResetCold = 0;
  UefiResetWarm = 1;
  UefiResetShutdown = 2;
  UefiResetPlatformSpecific = 3;

{ Maps the runtime ranges; once, after the kernel's page tables and
  heap are up. }
procedure InitializeUefiRuntime(const BootInformation: TBootInformation);
function UefiRuntimeIsAvailable: Boolean;

{ The services themselves (UEFI 2.10, 8.2). Every pointer must be to
  kernel memory. }
function CallUefiGetVariable(Name: PWideChar; Vendor: Pointer; Attributes: PLongWord; var DataSize: QWord;
  Data: Pointer): TUefiStatus;
function CallUefiGetNextVariableName(var NameSize: QWord; Name: PWideChar; Vendor: Pointer): TUefiStatus;
function CallUefiSetVariable(Name: PWideChar; Vendor: Pointer; Attributes: LongWord; DataSize: QWord;
  Data: Pointer): TUefiStatus;

{ Whether the firmware has the services of Mask (RuntimeSupported* of
  Boot.FirmwareResources), all of them. }
function UefiRuntimeSupports(Mask: LongWord): Boolean;
{ ResetSystem(ResetType, EFI_SUCCESS, 0, NULL): returns only if the
  firmware has no ResetSystem or it did not reset. }
procedure CallUefiResetSystem(ResetType: LongWord);
{ CapsuleHeaders: kernel addresses of CapsuleCount capsule headers;
  ScatterGatherList: the physical address of the first block
  descriptor. }
function CallUefiUpdateCapsule(CapsuleHeaders: PPointer; CapsuleCount: QWord; ScatterGatherList: QWord): TUefiStatus;
function CallUefiQueryCapsuleCapabilities(CapsuleHeaders: PPointer; CapsuleCount: QWord;
  out MaximumCapsuleSize: QWord; out ResetType: LongWord): TUefiStatus;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.Arch.PageTables,
  Kernel.Arch.Cpu,
  Kernel.Arch.ContextSwitch,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Debug.Output;

const
  RuntimeServicesSignature = QWord($56524553544E5552);   { 'RUNTSERV' }
  { Byte offsets in EFI_RUNTIME_SERVICES (after its 24-byte header). }
  OffsetGetVariable = 24 + 6 * 8;
  OffsetGetNextVariableName = 24 + 7 * 8;
  OffsetSetVariable = 24 + 8 * 8;
  OffsetResetSystem = 24 + 10 * 8;
  OffsetUpdateCapsule = 24 + 11 * 8;
  OffsetQueryCapsuleCapabilities = 24 + 12 * 8;
  { EFI_2_00_SYSTEM_TABLE_REVISION: the capsule services came with 2.0. }
  Revision20 = $00020000;
  MinimumTableSize = 24 + 14 * 8;
  CachingUncached = 1;
  CachingWriteCombining = 2;
  CachingWriteBack = 8;
  FpuAreaAlignment = 64;
  PageBytes = 4096;

type
  TFpuArea = array[0..ArchFpuStateSize + FpuAreaAlignment - 1] of Byte;

  TFirmwareCall = record
    PreviousLevel: TPriorityLevel;
    InterruptsWereEnabled: Boolean;
    PreviousRoot: QWord;
  end;

var
  Available: Boolean;
  FirmwareRoot: QWord;
  GetVariableService: TUefiGetVariable;
  GetNextVariableNameService: TUefiGetNextVariableName;
  SetVariableService: TUefiSetVariable;
  ResetSystemService: TUefiResetSystem;
  UpdateCapsuleService: TUefiUpdateCapsule;
  QueryCapsuleCapabilitiesService: TUefiQueryCapsuleCapabilities;
  RuntimeRevision: LongWord;
  SupportedServices: LongWord;
  CallMutex: TMutex;
  SavedFpuArea, FirmwareFpuArea: TFpuArea;

function AlignedArea(var Area: TFpuArea): Pointer;
begin
  Result := Pointer((PtrUInt(@Area[0]) + FpuAreaAlignment - 1) and not PtrUInt(FpuAreaAlignment - 1));
end;

function UefiRuntimeIsAvailable: Boolean;
begin
  Result := Available;
end;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('uefi');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function AttributesOf(const Range: TFirmwareRuntimeRange): LongWord;
begin
  case Range.Kind of
    FirmwareRangeCode:
      Result := MappingExecutable;
    FirmwareRangeDevice:
      Result := MappingWritable or MappingUncached;
  else
    Result := MappingWritable;
  end;
  if Range.Kind <> FirmwareRangeDevice then
    if (Range.Caching and CachingWriteBack) <> 0 then
      { Ordinary memory. }
    else if (Range.Caching and CachingWriteCombining) <> 0 then
      Result := Result or MappingWriteCombining
    else if (Range.Caching and CachingUncached) <> 0 then
      Result := Result or MappingUncached;
end;

function MapRuntimeRanges(const BootInformation: TBootInformation): Boolean;
var
  Index, Page: QWord;
  Range: TFirmwareRuntimeRange;
begin
  Result := False;
  FirmwareRoot := CreateAddressSpaceRoot;
  if FirmwareRoot = 0 then
    Exit;
  for Index := 0 to BootInformation.FirmwareRuntimeRangeCount - 1 do { unsigned-loop: FirmwareRuntimeRangeCount >= 1 (InitializeUefiRuntime checks) }
  begin
    Range := BootInformation.FirmwareRuntimeRanges[Index];
    if (Range.PhysicalStart + Range.PageCount * PageBytes > UserSpaceLimit) or (Range.PageCount = 0) then
      Exit;
    for Page := 0 to Range.PageCount - 1 do
      if not MapSupervisorPageInAddressSpace(FirmwareRoot, Range.PhysicalStart + Page * PageBytes,
        Range.PhysicalStart + Page * PageBytes, AttributesOf(Range)) then
        Exit;
  end;
  Result := True;
end;

procedure InitializeUefiRuntime(const BootInformation: TBootInformation);
var
  Table: PByte;
begin
  Available := False;
  InitializeMutex(CallMutex);
  if (BootInformation.FirmwareRuntimeServices = 0) or (BootInformation.FirmwareRuntimeRangeCount = 0) or
    (BootInformation.FirmwareRuntimeRangeCount > MaximumFirmwareRuntimeRanges) then
    Exit;
  Table := PByte(PhysicalToVirtual(BootInformation.FirmwareRuntimeServices));
  if (PQWord(Table)^ <> RuntimeServicesSignature) or (PLongWord(Table + 12)^ < MinimumTableSize) then
  begin
    Report('the runtime services table is not valid; firmware variables are not available');
    Exit;
  end;
  if not MapRuntimeRanges(BootInformation) then
  begin
    Report('the runtime ranges could not be mapped; firmware variables are not available');
    Exit;
  end;
  GetVariableService := TUefiGetVariable(PPointer(Table + OffsetGetVariable)^);
  GetNextVariableNameService := TUefiGetNextVariableName(PPointer(Table + OffsetGetNextVariableName)^);
  SetVariableService := TUefiSetVariable(PPointer(Table + OffsetSetVariable)^);
  ResetSystemService := TUefiResetSystem(PPointer(Table + OffsetResetSystem)^);
  UpdateCapsuleService := TUefiUpdateCapsule(PPointer(Table + OffsetUpdateCapsule)^);
  QueryCapsuleCapabilitiesService := TUefiQueryCapsuleCapabilities(PPointer(Table + OffsetQueryCapsuleCapabilities)^);
  RuntimeRevision := PLongWord(Table + 8)^;
  SupportedServices := BootInformation.FirmwareRuntimeSupported;
  if (Pointer(GetVariableService) = nil) or (Pointer(GetNextVariableNameService) = nil) or
    (Pointer(SetVariableService) = nil) then
    Exit;
  ArchInitializeFpuState(AlignedArea(FirmwareFpuArea));
  Available := True;
  DebugBeginMessage;
  DebugWriteTag('uefi');
  DebugWrite('runtime services at ');
  DebugWriteAddress(BootInformation.FirmwareRuntimeServices);
  DebugWrite(', ');
  DebugWriteDecimal(BootInformation.FirmwareRuntimeRangeCount);
  DebugWrite(' runtime ranges mapped 1:1 for variable calls; services supported ');
  DebugWriteHex(SupportedServices, 4);
  DebugWrite('h, revision ');
  DebugWriteHex(RuntimeRevision, 8);
  DebugWriteLine('h');
  DebugEndMessage;
end;

{ The switch to the firmware's address space is made at DispatchLevel
  (no other thread runs here until it is undone; on AArch64 it takes
  the ASID lock, a spin lock), interrupts are masked after it. }
procedure EnterFirmware(out Call: TFirmwareCall);
begin
  AcquireMutex(CallMutex);
  Call.PreviousLevel := RaisePriorityLevel(DispatchLevel);
  Call.PreviousRoot := ActiveAddressSpace;
  ActivateAddressSpace(FirmwareRoot);
  Call.InterruptsWereEnabled := SaveAndDisableInterrupts;
  ArchSaveFpuState(AlignedArea(SavedFpuArea));
  ArchRestoreFpuState(AlignedArea(FirmwareFpuArea));
end;

procedure LeaveFirmware(const Call: TFirmwareCall);
begin
  ArchRestoreFpuState(AlignedArea(SavedFpuArea));
  RestoreInterrupts(Call.InterruptsWereEnabled);
  ActivateAddressSpace(Call.PreviousRoot);
  LowerPriorityLevel(Call.PreviousLevel);
  ReleaseMutex(CallMutex);
end;

function CallUefiGetVariable(Name: PWideChar; Vendor: Pointer; Attributes: PLongWord; var DataSize: QWord;
  Data: Pointer): TUefiStatus;
var
  Call: TFirmwareCall;
begin
  if not Available then
    Exit(UefiUnsupported);
  EnterFirmware(Call);
  Result := GetVariableService(Name, Vendor, Attributes, @DataSize, Data);
  LeaveFirmware(Call);
end;

function CallUefiGetNextVariableName(var NameSize: QWord; Name: PWideChar; Vendor: Pointer): TUefiStatus;
var
  Call: TFirmwareCall;
begin
  if not Available then
    Exit(UefiUnsupported);
  EnterFirmware(Call);
  Result := GetNextVariableNameService(@NameSize, Name, Vendor);
  LeaveFirmware(Call);
end;

function CallUefiSetVariable(Name: PWideChar; Vendor: Pointer; Attributes: LongWord; DataSize: QWord;
  Data: Pointer): TUefiStatus;
var
  Call: TFirmwareCall;
begin
  if not Available then
    Exit(UefiUnsupported);
  EnterFirmware(Call);
  Result := SetVariableService(Name, Vendor, Attributes, DataSize, Data);
  LeaveFirmware(Call);
end;

function UefiRuntimeSupports(Mask: LongWord): Boolean;
begin
  Result := Available and ((SupportedServices and Mask) = Mask);
end;

procedure CallUefiResetSystem(ResetType: LongWord);
var
  Call: TFirmwareCall;
begin
  if not UefiRuntimeSupports(RuntimeSupportedResetSystem) or (Pointer(ResetSystemService) = nil) then
    Exit;
  EnterFirmware(Call);
  ResetSystemService(ResetType, UefiSuccess, 0, nil);
  LeaveFirmware(Call);
end;

function CapsuleServicesUsable(Mask: LongWord; Service: Pointer): Boolean;
begin
  Result := UefiRuntimeSupports(Mask) and (Service <> nil) and (RuntimeRevision >= Revision20);
end;

function CallUefiUpdateCapsule(CapsuleHeaders: PPointer; CapsuleCount: QWord; ScatterGatherList: QWord): TUefiStatus;
var
  Call: TFirmwareCall;
begin
  if not CapsuleServicesUsable(RuntimeSupportedUpdateCapsule, Pointer(UpdateCapsuleService)) then
    Exit(UefiUnsupported);
  EnterFirmware(Call);
  Result := UpdateCapsuleService(CapsuleHeaders, CapsuleCount, ScatterGatherList);
  LeaveFirmware(Call);
end;

function CallUefiQueryCapsuleCapabilities(CapsuleHeaders: PPointer; CapsuleCount: QWord;
  out MaximumCapsuleSize: QWord; out ResetType: LongWord): TUefiStatus;
var
  Call: TFirmwareCall;
begin
  MaximumCapsuleSize := 0;
  ResetType := 0;
  if not CapsuleServicesUsable(RuntimeSupportedQueryCapsuleCapabilities, Pointer(QueryCapsuleCapabilitiesService)) then
    Exit(UefiUnsupported);
  EnterFirmware(Call);
  Result := QueryCapsuleCapabilitiesService(CapsuleHeaders, CapsuleCount, @MaximumCapsuleSize, @ResetType);
  LeaveFirmware(Call);
end;

end.
