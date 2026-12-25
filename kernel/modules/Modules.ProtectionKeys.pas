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
  Supervisor protection keys for modules (docs/architecture/driver-
  framework-recovery.md, "Protection keys"; the processor's part in
  Kernel.Arch.ProtectionKeys): with pks=on, on a processor that has
  them (CPUID.(EAX=7,ECX=0):ECX[31]), the kernel image's data and bss
  pages get ProtectionKeyKernelData, but the pages a module may write
  by right: those holding a symbol the kernel exports (its variables,
  and its data an inline routine reaches), the boot processor's block
  and its static interrupt stacks (the interrupt entry writes there
  before it switches). A module's calls into the kernel's code go
  through thunks the loader makes (MakeKernelCallThunk), each a
  MOVABS R11 and a JMP to the thunks' common code.

  Off by default: pks=on turns it on. MeasureProtectionKeySwitches, once
  threads run, says what a switch of IA32_PKRS and a thunked call cost
  on this processor (time stamp counter cycles).

  Not covered: the same pages through the physical memory window (its
  large pages carry no key), the kernel heap (modules write the
  kernel's objects they are handed, device nodes and requests, by
  design), and kernel code a module reaches without a thunk, which runs
  with the module's rights until its first write into the kernel's data
  (that fault gives it the kernel's).
}
unit Modules.ProtectionKeys;

{$mode objfpc}

interface

const
  { A thunk's bytes: MOVABS R11, imm64 (10), JMP rel32 (5), INT3. }
  KernelCallThunkSize = 16;

{ At start, after the module area: pks=on turns the keys on and tags
  the kernel's data. Before the other processors start. }
procedure InitializeProtectionKeys;
function ModuleProtectionKeysAreOn: Boolean;
{ Address is in the kernel image's code (a routine a thunk is for). }
function AddressIsKernelCode(Address: QWord): Boolean;
{ Writes the thunk for Target at Place (its run address, in a module
  block not yet made executable). }
procedure MakeKernelCallThunk(Place: QWord; Target: QWord);
{ Once threads run (the thunks need the running thread's KernelCalls):
  the cost of a switch, said in the log. }
procedure MeasureProtectionKeySwitches;
{ For the recovery test's driver (driver.test=recoverypks): a quadword
  in the kernel's tagged data, which a module's write must not change. }
function ProtectionKeyProbeAddress: PQWord;
{ Kernel data pages tagged, kernel code given the kernel's rights by a
  fault so far. }
function ProtectionKeyTaggedPages: QWord;
function ProtectionKeyFaultsOpenedCount: QWord;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  {$ifdef CPUX86_64}
  Memory.Arch.PageTables,
  Kernel.Arch.DescriptorTables,
  {$endif}
  Memory.KernelHeap,
  Kernel.Arch.Cpu,
  Kernel.Arch.ProtectionKeys,
  Kernel.Options,
  Kernel.Processors,
  Kernel.Threads,
  Kernel.Scheduler,
  Debug.Output,
  Modules.Area,
  Modules.ExportTable,
  Modules.Loader;

const
  ProtectionKeysOption = 'pks';
  MeasuredRounds = 1000;

var
  KernelTextStart: Byte; external name 'KernelTextStart';
  KernelTextEnd: Byte; external name 'KernelTextEnd';
  KernelDataStart: Byte; external name 'KernelDataStart';
  KernelImageEnd: Byte; external name 'KernelImageEnd';
  KeysOn: Boolean;
  TaggedPages: QWord;
  { In the tagged data on purpose: the probe is the first quadword of
    the whole page in it, which holds nothing else. }
  ProbeArea: array[0..1023] of QWord;

function ModuleProtectionKeysAreOn: Boolean;
begin
  Result := KeysOn;
end;

function AddressIsKernelCode(Address: QWord): Boolean;
begin
  Result := (Address >= QWord(@KernelTextStart)) and (Address < QWord(@KernelTextEnd));
end;

function ProtectionKeyProbeAddress: PQWord;
begin
  Result := PQWord(RoundUpToPage(QWord(@ProbeArea[0])));
end;

function ProtectionKeyTaggedPages: QWord;
begin
  Result := TaggedPages;
end;

function ProtectionKeyFaultsOpenedCount: QWord;
begin
  Result := ProtectionKeyFaultsOpened;
end;

procedure MakeKernelCallThunk(Place: QWord; Target: QWord);
var
  Bytes: PByte;
  Displacement: Int64;
begin
  Bytes := PByte(Place);
  Bytes[0] := $49;
  Bytes[1] := $BB;
  PQWord(@Bytes[2])^ := Target;
  Bytes[10] := $E9;
  Displacement := Int64(KernelCallThunkEntry) - Int64(Place + 15);
  PLongInt(@Bytes[11])^ := LongInt(Displacement);
  Bytes[15] := $CC;
end;

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('pks');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function OptionAsksForKeys: Boolean;
var
  Value: array[0..15] of Char;
begin
  Result := GetKernelOptionValue(ProtectionKeysOption, @Value[0], SizeOf(Value)) and
    (Value[0] = 'o') and (Value[1] = 'n') and (Value[2] = #0);
end;

{$ifdef CPUX86_64}
procedure MarkRange(Kept: PByte; First, PageCount: QWord; Start, Size: QWord);
var
  Page: QWord;
begin
  if Size = 0 then
    Exit;
  Page := RoundDownToPage(Start);
  while Page < Start + Size do
  begin
    if (Page >= First) and (Page < First + PageCount * PageSize) then
      Kept[(Page - First) div PageSize] := 1;
    Page := Page + PageSize;
  end;
end;

procedure TagKernelData;
var
  First: QWord;
  PageCount: QWord;
  Kept: PByte;
  Index: QWord;
  Address: QWord;
  Stack: LongInt;
begin
  First := RoundDownToPage(QWord(@KernelDataStart));
  PageCount := (RoundUpToPage(QWord(@KernelImageEnd)) - First) div PageSize;
  Kept := AllocateZeroedKernelMemory(PageCount);
  if Kept = nil then
    Exit;
  Index := 0;
  while Index < KernelExportCount do
  begin
    Address := KernelExportAddressAt(Index);
    MarkRange(Kept, First, PageCount, Address, 1);
    Inc(Index);
  end;
  MarkRange(Kept, First, PageCount, QWord(CurrentProcessor), SizeOf(TProcessor));
  for Stack := 0 to 2 do
    if BootInterruptStackAt(Stack) <> nil then
      MarkRange(Kept, First, PageCount, QWord(BootInterruptStackAt(Stack)), InterruptStackSize);
  TaggedPages := 0;
  Index := 0;
  while Index < PageCount do
  begin
    if (Kept[Index] = 0) and SetKernelPageProtectionKey(First + Index * PageSize, ProtectionKeyKernelData) then
      Inc(TaggedPages);
    Inc(Index);
  end;
  FreeKernelMemory(Kept);
end;
{$endif}

procedure InitializeProtectionKeys;
var
  Asked: Boolean;
begin
  KeysOn := False;
  TaggedPages := 0;
  Asked := OptionAsksForKeys;
  if not ProtectionKeysSupported then
  begin
    if Asked then
      Say('pks=on: this processor has no supervisor protection keys (CPUID.(EAX=7,ECX=0):ECX[31] clear)');
    Exit;
  end;
  if not Asked then
  begin
    Say('supervisor protection keys available, off (pks=on turns them on for modules)');
    Exit;
  end;
  {$ifdef CPUX86_64}
  TurnOnProtectionKeys(PtrUInt(@PThreadControlBlock(nil)^.KernelCalls));
  SetProtectionKeyModuleCodeQuery(@IsModuleCodeAddress);
  TagKernelData;
  KeysOn := True;
  DebugBeginMessage;
  DebugWriteTag('pks');
  DebugWrite('on: ');
  DebugWriteDecimal(TaggedPages);
  DebugWrite(' kernel data pages carry key ');
  DebugWriteDecimal(ProtectionKeyKernelData);
  DebugWriteLine(', modules run with its writes disabled');
  DebugEndMessage;
  {$endif}
end;

procedure MeasuredRoutine;
begin
end;

procedure MeasureProtectionKeySwitches;
type
  TPlainRoutine = procedure;
var
  Block: QWord;
  Thunked: TPlainRoutine;
  Direct: TPlainRoutine;
  WereEnabled: Boolean;
  Round: LongInt;
  Start: QWord;
  SwitchCycles: QWord;
  ThunkedCycles: QWord;
  DirectCycles: QWord;
begin
  if not KeysOn or (CurrentThread = nil) then
    Exit;
  Block := AllocateModuleBlock(1);
  if Block = 0 then
    Exit;
  MakeKernelCallThunk(Block, QWord(@MeasuredRoutine));
  if not ProtectModulePages(Block, 1, ModuleProtectionCode) then
  begin
    FreeModuleBlock(Block, 1);
    Exit;
  end;
  Thunked := TPlainRoutine(Pointer(Block));
  Direct := @MeasuredRoutine;
  WereEnabled := SaveAndDisableInterrupts;
  Start := ReadTimeStampCounter;
  for Round := 1 to MeasuredRounds do
  begin
    SetProtectionKeyRights(ModuleProtectionKeyRights);
    SetProtectionKeyRights(0);
  end;
  SwitchCycles := (ReadTimeStampCounter - Start) div (2 * MeasuredRounds);
  SetProtectionKeyRights(ModuleProtectionKeyRights);
  Start := ReadTimeStampCounter;
  for Round := 1 to MeasuredRounds do
    Thunked();
  ThunkedCycles := (ReadTimeStampCounter - Start) div MeasuredRounds;
  Start := ReadTimeStampCounter;
  for Round := 1 to MeasuredRounds do
    Direct();
  DirectCycles := (ReadTimeStampCounter - Start) div MeasuredRounds;
  SetProtectionKeyRights(0);
  RestoreInterrupts(WereEnabled);
  FreeModuleBlock(Block, 1);
  DebugBeginMessage;
  DebugWriteTag('pks');
  DebugWrite('a switch of IA32_PKRS takes ');
  DebugWriteDecimal(SwitchCycles);
  DebugWrite(' cycles; a module''s call into the kernel ');
  DebugWriteDecimal(ThunkedCycles);
  DebugWrite(' through its thunk (both switches), ');
  DebugWriteDecimal(DirectCycles);
  DebugWriteLine(' direct');
  DebugEndMessage;
end;

end.
