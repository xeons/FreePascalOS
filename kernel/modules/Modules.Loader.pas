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
  The module loader (docs/architecture/module-loader.md, "Loading"),
  in Linux's order (kernel/module/main.c, load_module):

    1. the file is checked as an ELF relocatable object of this
       machine (elf_validity_cache_copy);
    2. its signature (module_sig_check): a module with no signature, or
       one by a key the kernel does not have, loads with a warning,
       unless driver.require-signature is set; a signature that does
       not verify is refused always (Linux: EKEYREJECTED is fatal even
       when signatures are not enforced);
    3. its manifest: its name and the kernel interface version it was
       built against, which must be this kernel's (vermagic);
    4. its sections are laid out and its block allocated in the module
       area (layout_and_allocate), read-write and not executable, and
       the allocated sections copied in;
    5. its symbols resolved against the kernel's export table
       (simplify_symbols): a symbol the kernel does not export is
       refused, naming the symbol and its unit, and whether the unit is
       outside the KPI;
    6. its relocations applied (apply_relocations), a value that does
       not fit refused;
    7. the regions get their permissions (code read and execute,
       read-only data read only, data read-write: module_enable_*);
    8. its units' initialization runs, then its entry routines in the
       order of its .fpos.init (do_init_module): each at once if its
       start stage has passed (every stage, for a module loaded from
       the system volume), else at its stage (the boot set's,
       Io.DriverStartup), as Linux calls a built-in driver's initcall
       at its level.

  A library module (its manifest's "library") offers its symbols to the
  modules that depend on it: a module's undefined symbols are resolved
  against the kernel's export table, then against the library modules
  its manifest's "depends" names, which must be loaded first (Linux's
  modules resolve against each other's EXPORT_SYMBOLs the same way;
  modprobe loads the dependencies first, as Modules.Requests does).

  A failure at any step frees what the load took: nothing half-loaded
  stays. Loads are one at a time (the loader's mutex, Linux's
  module_mutex). A module is never unloaded yet: its drivers stop and
  start as the device manager says, its code stays (the design's
  unload, with rundown and a grace period, is a later phase).
}
unit Modules.Loader;

{$mode objfpc}
{$pointermath on}

interface

const
  ModuleNameLength = 48;
  MaximumLoadedModules = 128;

type
  TModuleLoadStatus = (ModuleLoaded, ModuleAlreadyLoaded, ModuleNoLoader, ModuleNotElf, ModuleBadSignature,
    ModuleUnsignedRefused, ModuleNoManifest, ModuleBadManifest, ModuleWrongName, ModuleWrongInterface,
    ModuleBadLayout, ModuleNoMemory, ModuleUnknownSymbol, ModuleOutsideInterface, ModuleBadRelocation,
    ModuleBadEntries, ModuleTooMany, ModuleProtectionFailed, ModuleMissingDependency, ModuleBadExports);

  TLoadedModuleInfo = record
    Name: array[0..ModuleNameLength - 1] of Char;
    Base: QWord;
    Size: QWord;
    Signed: Boolean;
    EntryCount: LongInt;
    DriverCount: LongInt;
    { A library module (others link against it). }
    IsLibrary: Boolean;
    { Linked from the boot set the loader brought (Modules.BootSet). }
    FromBootSet: Boolean;
  end;

procedure InitializeModuleLoader;
{ Links the module Name from Contents (Size bytes; the buffer is the
  caller's, changed in place while checking the signature) and runs its
  entries. }
function LoadModuleFromMemory(Name: PChar; Contents: PByte; Size: QWord): TModuleLoadStatus;
{ The same for the boot set's modules (marked as from it). }
function LoadBootSetModule(Name: PChar; Contents: PByte; Size: QWord): TModuleLoadStatus;
function ModuleLoadStatusText(Status: TModuleLoadStatus): PChar;
function ModuleIsLoaded(Name: PChar): Boolean;
function LoadedModuleCount: LongInt;
function GetLoadedModule(Index: LongInt; out Info: TLoadedModuleInfo): Boolean;
{ The loaded module whose block holds Address; -1 if none. }
function FindModuleOfAddress(Address: QWord): LongInt;
{ Address is in a loaded module's code. No lock, no allocation (the
  exception handler's recovery points ask). }
function IsModuleCodeAddress(Address: QWord): Boolean;
{ Signatures must verify (driver.require-signature). }
function ModuleSignaturesRequired: Boolean;

implementation

uses
  Abi.SystemCalls,
  Elf64,
  Io.DriverStartup,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.Layout,
  Kernel.Mutex,
  Kernel.Options,
  Cryptography.Ed25519,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.TextBuffers,
  Io.MatchRuleText,
  Modules.ElfImage,
  Modules.Layout,
  Modules.Relocation,
  Modules.Manifest,
  Modules.ExportTable,
  Modules.Area,
  Runtime.Atomic,
  Debug.KernelSymbols,
  Debug.Output,
  Modules.ProtectionKeys,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Arch.ProtectionKeys;

const
  RequireSignatureOption = 'driver.require-signature';
  SignatureSectionName = '.fpos.signature';
  ManifestSectionName = '.fpos.manifest';
  InitSectionName = '.fpos.init';
  SymbolsSectionName = '.fpos.symbols';
  NoSymbolUnit = $FFFFFFFF;
  SignatureSize = 80;
  SignatureAlgorithmEd25519 = 1;
  MaximumManifestBytes = 16384;
  MaximumManifestRules = 128;

  InitKindUnitInitialization = 1;
  InitKindUnitFinalization = 2;
  InitKindEntry = 3;

{$ifdef CPUAARCH64}
  ModuleMachine = ElfMachineAarch64;
{$else}
  ModuleMachine = ElfMachineAmd64;
{$endif}

type
  TModuleSignature = packed record
    Magic: array[0..3] of Char;
    Version: Byte;
    Algorithm: Byte;
    Reserved: Word;
    KeyId: TModuleKeyId;
    Signature: array[0..Ed25519SignatureSize - 1] of Byte;
  end;
  PModuleSignature = ^TModuleSignature;

  TModuleInitHeader = packed record
    Magic: array[0..3] of Char;
    Version: LongWord;
    Count: LongWord;
    Reserved: LongWord;
  end;
  PModuleInitHeader = ^TModuleInitHeader;

  TModuleInitRecord = packed record
    Kind: LongWord;
    Stage: LongWord;
    Routine: QWord;
  end;
  PModuleInitRecord = ^TModuleInitRecord;

  TModuleRoutine = procedure;

  { A library module's symbol: the hash of its name (Modules.
    ExportTable's) and its address, sorted by hash. }
  TModuleExport = record
    NameHash: QWord;
    Address: QWord;
  end;
  PModuleExport = ^TModuleExport;

  { An entry that waits for its start stage (Io.DriverStartup). }
  TDeferredEntry = record
    Slot: LongInt;
    Routine: QWord;
  end;
  PDeferredEntry = ^TDeferredEntry;

  { .fpos.symbols (scripts/build-modules.py): the module's routines by
    section and offset, with their unit's and their own names. }
  TSymbolsHeader = packed record
    Magic: array[0..3] of Char;
    Version: LongWord;
    Count: LongWord;
    EntriesOffset: LongWord;
    NamesOffset: LongWord;
    NamesSize: LongWord;
  end;
  PSymbolsHeader = ^TSymbolsHeader;

  TSymbolsEntry = packed record
    Section: LongWord;
    Offset: LongWord;
    UnitNameOffset: LongWord;
    RoutineNameOffset: LongWord;
  end;
  PSymbolsEntry = ^TSymbolsEntry;

  { A routine of a loaded module, sorted by Address. }
  TModuleSymbol = record
    Address: QWord;
    UnitName: PChar;
    RoutineName: PChar;
  end;
  PModuleSymbol = ^TModuleSymbol;

  TLoadedModule = record
    Info: TLoadedModuleInfo;
    PageCount: QWord;
    { Its code, and its routines in it (nil: no table; the memory holds
      the names after the entries). }
    CodeStart: QWord;
    CodeEnd: QWord;
    Symbols: PModuleSymbol;
    SymbolCount: LongInt;
    { A library module's symbols for its dependents. }
    LibraryExports: PModuleExport;
    LibraryExportCount: LongInt;
    { Its manifest, kept to check what its later entries register. }
    Manifest: PChar;
    List: TModuleList;
    { Its protection key thunks (Modules.ProtectionKeys), a block of
      their own; 0 without them. }
    ThunkBlock: QWord;
    ThunkPages: QWord;
  end;

  { What one load holds, freed together whatever step failed. }
  TLoadWork = record
    Image: TModuleImage;
    SectionOffsets: PQWord;
    SymbolValues: PQWord;
    Slots: TModuleSlots;
    Layout: TModuleLayout;
    Manifest: PChar;
    List: TModuleList;
    Block: QWord;
    PageCount: QWord;
    Signed: Boolean;
    { The loaded library modules its manifest depends on (slots). }
    Dependencies: array[0..ModuleMaximumDependencies - 1] of LongInt;
    DependencyCount: LongInt;
    LibraryExports: PModuleExport;
    LibraryExportCount: LongInt;
    { Protection keys on: the thunks for the kernel routines it calls. }
    ThunkBlock: QWord;
    ThunkPages: QWord;
    ThunkCount: QWord;
  end;

var
  LoaderLock: TMutex;
  LoaderReady: Boolean;
  Modules: array[0..MaximumLoadedModules - 1] of TLoadedModule;
  ModuleCount: LongInt;

{ --- symbols for back traces --------------------------------------------- }

function IsModuleCodeAddress(Address: QWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if not AddressIsInModuleArea(Address) then
    Exit;
  for Index := 0 to ModuleCount - 1 do
    if (Address >= Modules[Index].CodeStart) and (Address < Modules[Index].CodeEnd) then
      Exit(True);
end;

{ No lock and no allocation: called in a panic. A module's record is
  complete before ModuleCount counts it. }
function FindModuleSymbol(Address: QWord; out UnitName, RoutineName, ModuleName: PChar;
  out Offset: QWord): Boolean;
var
  Index: LongInt;
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
  Module: ^TLoadedModule;
begin
  Result := False;
  UnitName := nil;
  RoutineName := nil;
  ModuleName := nil;
  Offset := 0;
  if not AddressIsInModuleArea(Address) then
    Exit;
  for Index := 0 to ModuleCount - 1 do
  begin
    Module := @Modules[Index];
    if (Address < Module^.CodeStart) or (Address >= Module^.CodeEnd) then
      Continue;
    ModuleName := @Module^.Info.Name[0];
    if (Module^.SymbolCount = 0) or (Address < Module^.Symbols[0].Address) then
      Exit;
    { The last routine starting at or before Address. }
    Low := 0;
    High := Module^.SymbolCount;
    while High - Low > 1 do
    begin
      Middle := Low + (High - Low) div 2;
      if Module^.Symbols[Middle].Address <= Address then
        Low := Middle
      else
        High := Middle;
    end;
    UnitName := Module^.Symbols[Low].UnitName;
    RoutineName := Module^.Symbols[Low].RoutineName;
    Offset := Address - Module^.Symbols[Low].Address;
    Exit(RoutineName <> nil);
  end;
end;

{ Symbols sorted by address (a shell sort: a module has some thousand
  routines at most). }
procedure SortModuleSymbols(Symbols: PModuleSymbol; Count: LongInt);
var
  Gap: LongInt;
  Index: LongInt;
  Place: LongInt;
  Moving: TModuleSymbol;
begin
  Gap := Count div 2;
  while Gap > 0 do
  begin
    for Index := Gap to Count - 1 do
    begin
      Moving := Symbols[Index];
      Place := Index;
      while (Place >= Gap) and (Symbols[Place - Gap].Address > Moving.Address) do
      begin
        Symbols[Place] := Symbols[Place - Gap];
        Dec(Place, Gap);
      end;
      Symbols[Place] := Moving;
    end;
    Gap := Gap div 2;
  end;
end;

{ The module's .fpos.symbols read into Module's table, at the addresses
  its sections were placed at. A module without one (or a damaged one)
  has no table: its routines are named "?" with the module's name. }
procedure ReadModuleSymbols(var Work: TLoadWork; var Module: TLoadedModule);
var
  Index: LongInt;
  Section: PElfSectionHeader;
  Contents: PByte;
  Header: PSymbolsHeader;
  Entries: PSymbolsEntry;
  Entry: PSymbolsEntry;
  Names: PChar;
  Count: LongInt;
  Kept: LongInt;
  Position: LongInt;
begin
  Module.CodeStart := Work.Block + Work.Layout.RegionOffset[ModuleRegionCode];
  Module.CodeEnd := Module.CodeStart + Work.Layout.RegionSize[ModuleRegionCode];
  Index := FindModuleSection(Work.Image, SymbolsSectionName);
  if Index <= 0 then
    Exit;
  Section := ModuleSection(Work.Image, LongWord(Index));
  Contents := ModuleSectionContents(Work.Image, LongWord(Index));
  if (Contents = nil) or (Section^.Size < SizeOf(TSymbolsHeader)) then
    Exit;
  Header := PSymbolsHeader(Contents);
  if (Header^.Magic[0] <> 'M') or (Header^.Magic[1] <> 'S') or (Header^.Magic[2] <> 'Y') or
     (Header^.Magic[3] <> 'M') or (Header^.Version <> 1) or
     (QWord(Header^.EntriesOffset) + QWord(Header^.Count) * SizeOf(TSymbolsEntry) > Section^.Size) or
     (QWord(Header^.NamesOffset) + Header^.NamesSize > Section^.Size) or (Header^.NamesSize = 0) or
     (Contents[Header^.NamesOffset + Header^.NamesSize - 1] <> 0) then
    Exit;
  Count := LongInt(Header^.Count);
  if Count = 0 then
    Exit;
  Module.Symbols := PModuleSymbol(AllocateZeroedKernelMemory(QWord(Count) * SizeOf(TModuleSymbol) +
    Header^.NamesSize));
  if Module.Symbols = nil then
    Exit;
  Names := PChar(PByte(Module.Symbols) + QWord(Count) * SizeOf(TModuleSymbol));
  CopyMemory(Names, Contents + Header^.NamesOffset, Header^.NamesSize);
  Entries := PSymbolsEntry(Contents + Header^.EntriesOffset);
  Kept := 0;
  for Position := 0 to Count - 1 do
  begin
    Entry := @Entries[Position];
    if (Entry^.Section = 0) or (Entry^.Section >= Work.Image.SectionCount) or
       (Work.SectionOffsets[Entry^.Section] = ModuleSectionNotPlaced) or
       (Entry^.Offset >= ModuleSection(Work.Image, Entry^.Section)^.Size) or
       (Entry^.RoutineNameOffset >= Header^.NamesSize) then
      Continue;
    Module.Symbols[Kept].Address := Work.Block + Work.SectionOffsets[Entry^.Section] + Entry^.Offset;
    if (Entry^.UnitNameOffset <> NoSymbolUnit) and (Entry^.UnitNameOffset < Header^.NamesSize) then
      Module.Symbols[Kept].UnitName := Names + Entry^.UnitNameOffset;
    Module.Symbols[Kept].RoutineName := Names + Entry^.RoutineNameOffset;
    Inc(Kept);
  end;
  SortModuleSymbols(Module.Symbols, Kept);
  Module.SymbolCount := Kept;
end;

{ The kernel heap's arena for an allocation from Caller
  (Memory.KernelHeap, "separated allocations"): a module's code gets
  its module's (its index and one), anything else the kernel's. No lock,
  as IsModuleCodeAddress. }
function ModuleArenaOfCaller(Caller: QWord): LongInt;
var
  Index: LongInt;
  Thread: PThreadControlBlock;
begin
  Result := 0;
  { Through a protection key thunk the allocation returns to the thunks'
    code: the module's return address is the thread's last thunked
    call's. }
  if AddressIsKernelCallReturn(Caller) then
  begin
    Thread := CurrentThread;
    if (Thread = nil) or (Thread^.KernelCalls.Depth = 0) or
       (Thread^.KernelCalls.Depth > KernelCallStackDepth) then
      Exit;
    Caller := Thread^.KernelCalls.Entries[Thread^.KernelCalls.Depth - 1].ReturnAddress;
  end;
  if not AddressIsInModuleArea(Caller) then
    Exit;
  for Index := 0 to ModuleCount - 1 do
    if (Caller >= Modules[Index].CodeStart) and (Caller < Modules[Index].CodeEnd) then
    begin
      if Index < KernelHeapArenaLimit then
        Result := Index + 1;
      Exit;
    end;
end;

procedure InitializeModuleLoader;
var
  ArenasOn: Boolean;
begin
  InitializeMutex(LoaderLock);
  InitializeModuleArea;
  ModuleCount := 0;
  LoaderReady := KernelExportTableIsValid;
  SetModuleSymbolRoutines(@FindModuleSymbol, @IsModuleCodeAddress);
  ArenasOn := SetKernelHeapArenas(@ModuleArenaOfCaller);
  { pks=on: the kernel's data tagged before any module loads. }
  InitializeProtectionKeys;
  DebugBeginMessage;
  DebugWriteTag('modules');
  if LoaderReady then
  begin
    DebugWrite('the kernel exports ');
    DebugWriteDecimal(KernelExportCount);
    DebugWrite(' symbols, interface ');
    DebugWriteHex(KernelInterfaceVersion, 16);
    if ModuleSignaturesRequired then
      DebugWriteLine('; signatures required')
    else
      DebugWriteLine('');
  end
  else
    DebugWriteLine('no export table: modules cannot be loaded');
  DebugEndMessage;
  if not ArenasOn then
  begin
    DebugBeginMessage;
    DebugWriteTag('modules');
    DebugWriteLine('no address space for heap arenas: modules allocate from the kernel''s');
    DebugEndMessage;
  end;
end;

function ModuleSignaturesRequired: Boolean;
begin
  Result := KernelOptionIsSet(RequireSignatureOption);
end;

function ModuleLoadStatusText(Status: TModuleLoadStatus): PChar;
begin
  case Status of
    ModuleLoaded: Result := 'loaded';
    ModuleAlreadyLoaded: Result := 'loaded already';
    ModuleNoLoader: Result := 'the kernel has no export table';
    ModuleNotElf: Result := 'not a module of this machine';
    ModuleBadSignature: Result := 'its signature does not verify';
    ModuleUnsignedRefused: Result := 'unsigned, and driver.require-signature is set';
    ModuleNoManifest: Result := 'it has no manifest';
    ModuleBadManifest: Result := 'its manifest cannot be read';
    ModuleWrongName: Result := 'its manifest names another module';
    ModuleWrongInterface: Result := 'it was built against another kernel (interface version)';
    ModuleBadLayout: Result := 'its sections cannot be laid out';
    ModuleNoMemory: Result := 'no memory or module area left';
    ModuleUnknownSymbol: Result := 'it uses a symbol the kernel does not export';
    ModuleOutsideInterface: Result := 'it uses a unit outside the kernel programming interface';
    ModuleBadRelocation: Result := 'a relocation cannot be applied';
    ModuleBadEntries: Result := 'its entry table is damaged';
    ModuleTooMany: Result := 'too many modules';
    ModuleMissingDependency: Result := 'a library module it depends on is not loaded';
    ModuleBadExports: Result := 'two of its exported symbols have one hash';
  else
    Result := 'its pages could not be protected';
  end;
end;

procedure SayModule(Name: PChar; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite(Name);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayRefused(Name: PChar; Status: TModuleLoadStatus; Detail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite(Name);
  DebugWrite(' refused: ');
  DebugWrite(ModuleLoadStatusText(Status));
  if (Detail <> nil) and (Detail^ <> #0) then
  begin
    DebugWrite(' (');
    DebugWrite(Detail);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function FindLoaded(Name: PChar): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to ModuleCount - 1 do
    if TextIsEqual(@Modules[Index].Info.Name[0], Name) then
      Exit(Index);
  Result := -1;
end;

function ModuleIsLoaded(Name: PChar): Boolean;
begin
  AcquireMutex(LoaderLock);
  Result := FindLoaded(Name) >= 0;
  ReleaseMutex(LoaderLock);
end;

function LoadedModuleCount: LongInt;
begin
  Result := ModuleCount;
end;

function GetLoadedModule(Index: LongInt; out Info: TLoadedModuleInfo): Boolean;
begin
  AcquireMutex(LoaderLock);
  Result := (Index >= 0) and (Index < ModuleCount);
  if Result then
    Info := Modules[Index].Info
  else
    ZeroMemory(@Info, SizeOf(Info));
  ReleaseMutex(LoaderLock);
end;

function FindModuleOfAddress(Address: QWord): LongInt;
var
  Index: LongInt;
begin
  if not AddressIsInModuleArea(Address) then
    Exit(-1);
  for Index := 0 to ModuleCount - 1 do
    if (Address >= Modules[Index].Info.Base) and (Address < Modules[Index].Info.Base + Modules[Index].Info.Size) then
      Exit(Index);
  Result := -1;
end;

{ --- the steps ---------------------------------------------------------- }

function CheckSignature(Name: PChar; var Work: TLoadWork): TModuleLoadStatus;
var
  Index: LongInt;
  Section: PElfSectionHeader;
  Stored: TModuleSignature;
  KeyId: TModuleKeyId;
  Place: PByte;
begin
  Result := ModuleLoaded;
  Work.Signed := False;
  Index := FindModuleSection(Work.Image, SignatureSectionName);
  if Index > 0 then
  begin
    Section := ModuleSection(Work.Image, LongWord(Index));
    Place := ModuleSectionContents(Work.Image, LongWord(Index));
    { A signature with no bytes in the file (SHT_NOBITS, SHT_NULL) is
      damaged, not absent. }
    if (Section^.Size <> SignatureSize) or (Place = nil) then
      Exit(ModuleBadSignature);
    CopyMemory(@Stored, Place, SizeOf(Stored));
    if (Stored.Magic[0] <> 'F') or (Stored.Magic[1] <> 'S') or (Stored.Magic[2] <> 'I') or (Stored.Magic[3] <> 'G') or
       (Stored.Version <> 1) or (Stored.Algorithm <> SignatureAlgorithmEd25519) then
      Exit(ModuleBadSignature);
    GetKernelSigningKeyId(KeyId);
    if not MemoryIsEqual(@KeyId[0], @Stored.KeyId[0], SizeOf(KeyId)) then
    begin
      { Linux: a key the kernel does not have (ENOKEY) is as unsigned. }
      if ModuleSignaturesRequired then
        Exit(ModuleUnsignedRefused);
      SayModule(Name, 'signed by a key this kernel does not have: loaded as unsigned');
      Exit;
    end;
    { The signature covers the file with its own bytes zeroed. }
    ZeroMemory(Place, SignatureSize);
    if not Ed25519Verify(KernelSigningKey, Work.Image.Contents, Work.Image.Size, @Stored.Signature[0]) then
      Exit(ModuleBadSignature);
    Work.Signed := True;
    Exit;
  end;
  if ModuleSignaturesRequired then
    Exit(ModuleUnsignedRefused);
  SayModule(Name, 'not signed: loaded all the same (driver.require-signature refuses such modules)');
end;

function ReadManifest(Name: PChar; var Work: TLoadWork): TModuleLoadStatus;
var
  Index: LongInt;
  Section: PElfSectionHeader;
  ModuleCountInList: LongInt;
  RuleCount: LongInt;
begin
  Index := FindModuleSection(Work.Image, ManifestSectionName);
  if Index <= 0 then
    Exit(ModuleNoManifest);
  Section := ModuleSection(Work.Image, LongWord(Index));
  if (Section^.Size = 0) or (Section^.Size > MaximumManifestBytes) or
     (ModuleSectionContents(Work.Image, LongWord(Index)) = nil) then
    Exit(ModuleBadManifest);
  Work.Manifest := PChar(AllocateKernelMemory(Section^.Size + 1));
  if Work.Manifest = nil then
    Exit(ModuleNoMemory);
  CopyMemory(Work.Manifest, ModuleSectionContents(Work.Image, LongWord(Index)), Section^.Size);
  Work.Manifest[Section^.Size] := #0;
  CountModuleList(Work.Manifest, ModuleCountInList, RuleCount);
  if (ModuleCountInList <> 1) or (RuleCount > MaximumManifestRules) then
    Exit(ModuleBadManifest);
  Work.List.Modules := AllocateZeroedKernelMemory(SizeOf(TModuleListEntry));
  Work.List.Rules := AllocateZeroedKernelMemory(SizeOf(TModuleRule) * QWord(RuleCount + 1));
  if (Work.List.Modules = nil) or (Work.List.Rules = nil) then
    Exit(ModuleNoMemory);
  Work.List.ModuleCapacity := 1;
  Work.List.RuleCapacity := RuleCount;
  if ParseModuleList(Work.Manifest, Work.List) <> ModuleListValid then
    Exit(ModuleBadManifest);
  if not TextIsEqual(Work.List.Modules[0].Name, Name) then
    Exit(ModuleWrongName);
  if not Work.List.HasInterface or (Work.List.InterfaceVersion <> KernelInterfaceVersion) then
    Exit(ModuleWrongInterface);
  Result := ModuleLoaded;
end;

{ Binary search of a library module's sorted symbols. }
function FindModuleExport(LibraryExports: PModuleExport; Count: LongInt; Hash: QWord; out Address: QWord): Boolean;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  Low := 0;
  High := Count - 1;
  while Low <= High do
  begin
    Middle := Low + (High - Low) div 2;
    if LibraryExports[Middle].NameHash = Hash then
    begin
      Address := LibraryExports[Middle].Address;
      Exit(True);
    end;
    if LibraryExports[Middle].NameHash < Hash then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Address := 0;
  Result := False;
end;

{ The kernel's export table, then the library modules the module
  depends on (Context: its TLoadWork). }
{ The thunk for the kernel routine Target (Modules.ProtectionKeys), made
  when first asked for; Target itself if there is no room. }
function ThunkFor(var Work: TLoadWork; Target: QWord): QWord;
var
  Index: QWord;
  Place: QWord;
begin
  Result := Target;
  if Work.ThunkBlock = 0 then
  begin
    Work.ThunkPages := RoundUpToPage(QWord(Work.Image.SymbolCount) * KernelCallThunkSize) div PageSize;
    if Work.ThunkPages = 0 then
      Exit;
    Work.ThunkBlock := AllocateModuleBlock(Work.ThunkPages);
    if Work.ThunkBlock = 0 then
      Exit;
  end;
  { Two names of one routine share it. }
  Index := 0;
  while Index < Work.ThunkCount do
  begin
    Place := Work.ThunkBlock + Index * KernelCallThunkSize;
    if PQWord(Place + 2)^ = Target then
      Exit(Place);
    Inc(Index);
  end;
  if (Work.ThunkCount + 1) * KernelCallThunkSize > Work.ThunkPages * PageSize then
    Exit;
  Place := Work.ThunkBlock + Work.ThunkCount * KernelCallThunkSize;
  MakeKernelCallThunk(Place, Target);
  Inc(Work.ThunkCount);
  Result := Place;
end;

function ResolveForModule(Name: PChar; Context: Pointer; out Address: QWord): Boolean;
var
  Work: ^TLoadWork;
  Index: LongInt;
  Hash: QWord;
  Slot: LongInt;
begin
  Work := Context;
  Result := FindKernelExport(Name, Address);
  if Result then
  begin
    { With protection keys, a call into the kernel's code switches. }
    if ModuleProtectionKeysAreOn and AddressIsKernelCode(Address) then
      Address := ThunkFor(Work^, Address);
    Exit;
  end;
  if Work^.DependencyCount = 0 then
    Exit;
  Hash := HashSymbolName(Name);
  for Index := 0 to Work^.DependencyCount - 1 do
  begin
    Slot := Work^.Dependencies[Index];
    if FindModuleExport(Modules[Slot].LibraryExports, Modules[Slot].LibraryExportCount, Hash, Address) then
      Exit(True);
  end;
end;

{ The library modules the manifest depends on, which must be loaded
  (the loader's mutex held). }
function FindDependencies(Name: PChar; var Work: TLoadWork): TModuleLoadStatus;
var
  Index: LongInt;
  Slot: LongInt;
  Entry: PModuleListEntry;
  Detail: array[0..127] of Char;
begin
  Result := ModuleLoaded;
  Entry := @Work.List.Modules[0];
  Work.DependencyCount := 0;
  for Index := 0 to Entry^.DependencyCount - 1 do
  begin
    Slot := FindLoaded(Entry^.Depends[Index]);
    if (Slot < 0) or not Modules[Slot].Info.IsLibrary then
    begin
      CopyText(@Detail[0], Entry^.Depends[Index], SizeOf(Detail));
      if Slot < 0 then
        AppendText(@Detail[0], SizeOf(Detail), ', which is not loaded')
      else
        AppendText(@Detail[0], SizeOf(Detail), ', which is no library module');
      SayRefused(Name, ModuleMissingDependency, @Detail[0]);
      Exit(ModuleMissingDependency);
    end;
    Work.Dependencies[Work.DependencyCount] := Slot;
    Inc(Work.DependencyCount);
  end;
end;

procedure SortExports(LibraryExports: PModuleExport; Count: LongInt);
var
  Index: LongInt;
  Position: LongInt;
  Moving: TModuleExport;
begin
  { Shell sort: a library has a few thousand symbols. }
  Index := 1;
  while Index < Count do
  begin
    Moving := LibraryExports[Index];
    Position := Index - 1;
    while (Position >= 0) and (LibraryExports[Position].NameHash > Moving.NameHash) do
    begin
      LibraryExports[Position + 1] := LibraryExports[Position];
      Dec(Position);
    end;
    LibraryExports[Position + 1] := Moving;
    Inc(Index);
  end;
end;

{ A library module's symbols for its dependents: every global or weak
  symbol it defines in a section it keeps, at its final address. }
function CollectExports(Name: PChar; var Work: TLoadWork): TModuleLoadStatus;
var
  Index: LongInt;
  Symbol: PElf64Symbol;
  Binding: Byte;
  Count: LongInt;
begin
  Result := ModuleLoaded;
  Count := 0;
  for Index := 1 to LongInt(Work.Image.SymbolCount) - 1 do
  begin
    Symbol := ModuleSymbol(Work.Image, LongWord(Index));
    Binding := ModuleSymbolBinding(Symbol^);
    if ((Binding = ElfSymbolBindingGlobal) or (Binding = ElfSymbolBindingWeak)) and
       (Symbol^.SectionIndex <> SymbolUndefinedSection) and (Symbol^.SectionIndex < Work.Image.SectionCount) and
       (Work.SectionOffsets[Symbol^.SectionIndex] <> ModuleSectionNotPlaced) then
      Inc(Count);
  end;
  Work.LibraryExports := AllocateKernelMemory(SizeOf(TModuleExport) * QWord(Count + 1));
  if Work.LibraryExports = nil then
  begin
    SayRefused(Name, ModuleNoMemory, nil);
    Exit(ModuleNoMemory);
  end;
  Count := 0;
  for Index := 1 to LongInt(Work.Image.SymbolCount) - 1 do
  begin
    Symbol := ModuleSymbol(Work.Image, LongWord(Index));
    Binding := ModuleSymbolBinding(Symbol^);
    if ((Binding = ElfSymbolBindingGlobal) or (Binding = ElfSymbolBindingWeak)) and
       (Symbol^.SectionIndex <> SymbolUndefinedSection) and (Symbol^.SectionIndex < Work.Image.SectionCount) and
       (Work.SectionOffsets[Symbol^.SectionIndex] <> ModuleSectionNotPlaced) then
    begin
      Work.LibraryExports[Count].NameHash := HashSymbolName(ModuleSymbolName(Work.Image, LongWord(Index)));
      Work.LibraryExports[Count].Address := Work.SymbolValues[Index];
      Inc(Count);
    end;
  end;
  SortExports(Work.LibraryExports, Count);
  Work.LibraryExportCount := Count;
  for Index := 1 to Count - 1 do
    if Work.LibraryExports[Index].NameHash = Work.LibraryExports[Index - 1].NameHash then
    begin
      SayRefused(Name, ModuleBadExports, nil);
      Exit(ModuleBadExports);
    end;
end;

{ The unit a Free Pascal symbol names ("IO.DMA_$$_ALLOCATEDMABUFFER",
  "U_$IO.DMA_$$_X", "RTTI_$IO.DMA_$$_T"), upper case, into Text. }
procedure SymbolUnit(Symbol: PChar; Text: PChar; Capacity: LongInt);
var
  Start: PChar;
  Length: LongInt;
begin
  Text[0] := #0;
  Start := Symbol;
  while (Symbol^ <> #0) and not ((Symbol[0] = '_') and (Symbol[1] = '$') and (Symbol[2] = '$') and
    (Symbol[3] = '_')) do
  begin
    if (Symbol[0] = '_') and (Symbol[1] = '$') and (Symbol - Start <= 12) then
      Start := Symbol + 2;
    Inc(Symbol);
  end;
  if Symbol^ = #0 then
    Exit;
  Length := Symbol - Start;
  if Length >= Capacity then
    Length := Capacity - 1;
  CopyMemory(Text, Start, Length);
  Text[Length] := #0;
end;

{ Whether any symbol of the unit is exported: a unit outside the KPI
  has none, so its routine is "outside the interface" rather than
  "unknown". The unit's start marker, which every unit object has, is
  exported with the unit. }
function UnitIsExported(UnitName: PChar): Boolean;
var
  Marker: array[0..ModuleNameLength * 2 - 1] of Char;
  Address: QWord;
begin
  CopyText(@Marker[0], 'DEBUGSTART_$', SizeOf(Marker));
  AppendText(@Marker[0], SizeOf(Marker), UnitName);
  Result := FindKernelExport(@Marker[0], Address);
end;

function ResolveSymbols(Name: PChar; var Work: TLoadWork): TModuleLoadStatus;
var
  Failed: LongWord;
  Resolution: TSymbolResolution;
  UnitName: array[0..ModuleNameLength * 2 - 1] of Char;
  Detail: array[0..255] of Char;
  Symbol: PChar;
begin
  Result := ModuleLoaded;
  Resolution := ResolveModuleSymbols(Work.Image, Work.SectionOffsets, Work.Block, @ResolveForModule, @Work,
    Work.SymbolValues, Failed);
  if Resolution = SymbolsResolved then
    Exit;
  Symbol := ModuleSymbolName(Work.Image, Failed);
  CopyText(@Detail[0], Symbol, SizeOf(Detail));
  if Resolution <> SymbolUnknown then
  begin
    AppendText(@Detail[0], SizeOf(Detail), ': a common or misplaced symbol');
    SayRefused(Name, ModuleBadLayout, @Detail[0]);
    Exit(ModuleBadLayout);
  end;
  SymbolUnit(Symbol, @UnitName[0], SizeOf(UnitName));
  Result := ModuleUnknownSymbol;
  if UnitName[0] <> #0 then
  begin
    if UnitIsExported(@UnitName[0]) then
      AppendText(@Detail[0], SizeOf(Detail), ', which its unit, in the KPI, does not export')
    else
    begin
      AppendText(@Detail[0], SizeOf(Detail), ': unit ');
      AppendText(@Detail[0], SizeOf(Detail), @UnitName[0]);
      AppendText(@Detail[0], SizeOf(Detail), ' is not in the KPI');
      Result := ModuleOutsideInterface;
    end;
  end;
  SayRefused(Name, Result, @Detail[0]);
end;

function RelocateModule(Name: PChar; var Work: TLoadWork): TModuleLoadStatus;
var
  Failure: TRelocationFailure;
  Detail: array[0..255] of Char;
begin
  if ApplyModuleRelocations(Work.Image, Work.Layout, Work.SectionOffsets, Work.SymbolValues, Work.Slots,
    PByte(Work.Block), Work.Block, Failure) then
    Exit(ModuleLoaded);
  CopyText(@Detail[0], ModuleSectionName(Work.Image, Failure.Section), SizeOf(Detail));
  AppendText(@Detail[0], SizeOf(Detail), ', type ');
  AppendDecimalText(@Detail[0], SizeOf(Detail), Failure.RelocationType);
  AppendText(@Detail[0], SizeOf(Detail), ', ');
  AppendText(@Detail[0], SizeOf(Detail), ModuleSymbolName(Work.Image, Failure.Symbol));
  AppendText(@Detail[0], SizeOf(Detail), ': ');
  AppendText(@Detail[0], SizeOf(Detail), Failure.Reason);
  SayRefused(Name, ModuleBadRelocation, @Detail[0]);
  Result := ModuleBadRelocation;
end;

function ProtectRegions(var Work: TLoadWork): Boolean;
begin
  Result := ((Work.ThunkBlock = 0) or ProtectModulePages(Work.ThunkBlock, Work.ThunkPages, ModuleProtectionCode)) and
    ProtectModulePages(Work.Block + Work.Layout.RegionOffset[ModuleRegionCode],
      Work.Layout.RegionSize[ModuleRegionCode] div PageSize, ModuleProtectionCode) and
    ProtectModulePages(Work.Block + Work.Layout.RegionOffset[ModuleRegionReadOnly],
      Work.Layout.RegionSize[ModuleRegionReadOnly] div PageSize, ModuleProtectionReadOnly);
end;

{ The relocated .fpos.init in the block; nil if it is missing or does
  not hold what its header says. }
function InitTable(var Work: TLoadWork; out Records: PModuleInitRecord): PModuleInitHeader;
var
  Index: LongInt;
  Section: PElfSectionHeader;
begin
  Result := nil;
  Records := nil;
  Index := FindModuleSection(Work.Image, InitSectionName);
  if (Index <= 0) or (Work.SectionOffsets[Index] = ModuleSectionNotPlaced) then
    Exit;
  Section := ModuleSection(Work.Image, LongWord(Index));
  if Section^.Size < SizeOf(TModuleInitHeader) then
    Exit;
  Result := PModuleInitHeader(Work.Block + Work.SectionOffsets[Index]);
  if (Result^.Magic[0] <> 'F') or (Result^.Magic[1] <> 'I') or (Result^.Magic[2] <> 'N') or
     (Result^.Magic[3] <> 'I') or (Result^.Version <> 1) or
     (QWord(Result^.Count) * SizeOf(TModuleInitRecord) > Section^.Size - SizeOf(TModuleInitHeader)) then
    Exit(nil);
  Records := PModuleInitRecord(PByte(Result) + SizeOf(TModuleInitHeader));
end;

function EntriesAreInside(var Work: TLoadWork; Header: PModuleInitHeader; Records: PModuleInitRecord): Boolean;
var
  Index: LongInt;
  CodeStart: QWord;
  CodeEnd: QWord;
begin
  CodeStart := Work.Block + Work.Layout.RegionOffset[ModuleRegionCode];
  CodeEnd := CodeStart + Work.Layout.RegionSize[ModuleRegionCode];
  for Index := 0 to LongInt(Header^.Count) - 1 do
    if (Records[Index].Routine < CodeStart) or (Records[Index].Routine >= CodeEnd) or
       (Records[Index].Kind < InitKindUnitInitialization) or (Records[Index].Kind > InitKindEntry) or
       (Records[Index].Stage > LongWord(Ord(High(TDriverStartupStage)))) then
      Exit(False);
  Result := True;
end;

{ Said when a driver the module registered has a rule its manifest
  does not: the index would then not load it for such a device. }
procedure CheckRulesAgainstManifest(Name: PChar; constref List: TModuleList; FirstDriver: LongInt);
var
  Index: LongInt;
  Driver: PDriverDescription;
  Match: PDeviceMatch;
  Text: TMatchText;
  Rule: LongInt;
  Found: Boolean;
begin
  for Index := FirstDriver to DeviceDriverCount - 1 do
  begin
    Driver := DeviceDriverAt(Index);
    if (Driver = nil) or (Driver^.Matches = nil) then
      Continue;
    Match := Driver^.Matches;
    while Match^.Bus <> 0 do
    begin
      FormatMatchRule(Match^, Text);
      Found := False;
      for Rule := 0 to List.RuleCount - 1 do
        if (List.Rules[Rule].Match.Bus = Match^.Bus) and
           (TextIsEqual(List.Rules[Rule].Text, @Text[0])) then
          Found := True;
      if not Found then
      begin
        DebugBeginMessage;
        DebugWriteTag('modules');
        DebugWrite(Name);
        DebugWrite(': driver ');
        DebugWrite(Driver^.Name);
        DebugWrite(' has rule ');
        DebugWrite(BusNameText(Match^.Bus));
        DebugWrite(' ');
        DebugWrite(@Text[0]);
        if (Match^.Bus = DeviceBusUsb) and ((Driver^.Flags and DriverFlagUsbDevice) <> 0) then
          DebugWrite(' device');
        DebugWriteLine(', which its index entry does not have');
        DebugEndMessage;
      end;
      Inc(Match);
    end;
  end;
end;

procedure FreeWork(var Work: TLoadWork; KeepBlock: Boolean);
begin
  if Work.SectionOffsets <> nil then
    FreeKernelMemory(Work.SectionOffsets);
  if Work.SymbolValues <> nil then
    FreeKernelMemory(Work.SymbolValues);
  if Work.Slots.AddressSlots <> nil then
    FreeKernelMemory(Work.Slots.AddressSlots);
  if Work.Slots.VeneerSlots <> nil then
    FreeKernelMemory(Work.Slots.VeneerSlots);
  { A loaded module keeps its manifest and exports (KeepBlock). }
  if not KeepBlock then
  begin
    if Work.Manifest <> nil then
      FreeKernelMemory(Work.Manifest);
    if Work.List.Modules <> nil then
      FreeKernelMemory(Work.List.Modules);
    if Work.List.Rules <> nil then
      FreeKernelMemory(Work.List.Rules);
    if Work.LibraryExports <> nil then
      FreeKernelMemory(Work.LibraryExports);
  end;
  if not KeepBlock and (Work.Block <> 0) then
    FreeModuleBlock(Work.Block, Work.PageCount);
  if not KeepBlock and (Work.ThunkBlock <> 0) then
    FreeModuleBlock(Work.ThunkBlock, Work.ThunkPages);
end;

function LinkModule(Name: PChar; Contents: PByte; Size: QWord; var Work: TLoadWork): TModuleLoadStatus;
var
  Index: LongInt;
  Section: PElfSectionHeader;
  ImageStatus: TModuleImageStatus;
begin
  ImageStatus := OpenModuleImage(Contents, Size, ModuleMachine, Work.Image);
  if ImageStatus <> ModuleImageValid then
  begin
    SayRefused(Name, ModuleNotElf, ModuleImageStatusText(ImageStatus));
    Exit(ModuleNotElf);
  end;
  Result := CheckSignature(Name, Work);
  if Result = ModuleLoaded then
    Result := ReadManifest(Name, Work);
  if Result <> ModuleLoaded then
  begin
    SayRefused(Name, Result, nil);
    Exit;
  end;
  Result := FindDependencies(Name, Work);
  if Result <> ModuleLoaded then
    Exit;
  Work.SectionOffsets := AllocateZeroedKernelMemory(SizeOf(QWord) * (QWord(Work.Image.SectionCount) + 1));
  Work.SymbolValues := AllocateZeroedKernelMemory(SizeOf(QWord) * (QWord(Work.Image.SymbolCount) + 1));
  Work.Slots.AddressSlots := AllocateZeroedKernelMemory(SizeOf(LongInt) * (QWord(Work.Image.SymbolCount) + 1));
  Work.Slots.VeneerSlots := AllocateZeroedKernelMemory(SizeOf(LongInt) * (QWord(Work.Image.SymbolCount) + 1));
  if (Work.SectionOffsets = nil) or (Work.SymbolValues = nil) or (Work.Slots.AddressSlots = nil) or
     (Work.Slots.VeneerSlots = nil) then
  begin
    SayRefused(Name, ModuleNoMemory, nil);
    Exit(ModuleNoMemory);
  end;
  CountArchitectureSlots(Work.Image, Work.Slots);
  if not LayOutModule(Work.Image, Work.SectionOffsets, Work.Slots.VeneerSlotCount, Work.Slots.AddressSlotCount,
    Work.Layout) or (Work.Layout.TotalSize = 0) then
  begin
    SayRefused(Name, ModuleBadLayout, nil);
    Exit(ModuleBadLayout);
  end;
  Work.PageCount := Work.Layout.TotalSize div PageSize;
  Work.Block := AllocateModuleBlock(Work.PageCount);
  if Work.Block = 0 then
  begin
    SayRefused(Name, ModuleNoMemory, nil);
    Exit(ModuleNoMemory);
  end;
  for Index := 1 to LongInt(Work.Image.SectionCount) - 1 do
  begin
    Section := ModuleSection(Work.Image, LongWord(Index));
    if (Work.SectionOffsets[Index] <> ModuleSectionNotPlaced) and (Section^.SectionType <> ElfSectionNoBits) then
      CopyMemory(PByte(Work.Block + Work.SectionOffsets[Index]), ModuleSectionContents(Work.Image, LongWord(Index)),
        Section^.Size);
  end;
  Result := ResolveSymbols(Name, Work);
  if Result = ModuleLoaded then
    Result := RelocateModule(Name, Work);
  if (Result = ModuleLoaded) and Work.List.Modules[0].IsLibrary then
    Result := CollectExports(Name, Work);
end;

{ An entry whose stage came (Io.DriverStartup): called, and what its
  drivers registered checked against the module's manifest. }
procedure RunDeferredEntry(Context: Pointer);
var
  Entry: PDeferredEntry;
  FirstDriver: LongInt;
begin
  Entry := PDeferredEntry(Context);
  FirstDriver := DeviceDriverCount;
  TModuleRoutine(Pointer(Entry^.Routine))();
  Inc(Modules[Entry^.Slot].Info.DriverCount, DeviceDriverCount - FirstDriver);
  CheckRulesAgainstManifest(@Modules[Entry^.Slot].Info.Name[0], Modules[Entry^.Slot].List, FirstDriver);
  FreeKernelMemory(Entry);
end;

function LoadModule(Name: PChar; Contents: PByte; Size: QWord; FromBootSet: Boolean): TModuleLoadStatus;
var
  Work: TLoadWork;
  Header: PModuleInitHeader;
  Records: PModuleInitRecord;
  Index: LongInt;
  FirstDriver: LongInt;
  EntryCount: LongInt;
  DeferredCount: LongInt;
  Slot: LongInt;
  Deferred: PDeferredEntry;
begin
  if not LoaderReady then
    Exit(ModuleNoLoader);
  AcquireMutex(LoaderLock);
  if FindLoaded(Name) >= 0 then
  begin
    ReleaseMutex(LoaderLock);
    Exit(ModuleAlreadyLoaded);
  end;
  if ModuleCount >= MaximumLoadedModules then
  begin
    ReleaseMutex(LoaderLock);
    SayRefused(Name, ModuleTooMany, nil);
    Exit(ModuleTooMany);
  end;
  ZeroMemory(@Work, SizeOf(Work));
  Result := LinkModule(Name, Contents, Size, Work);
  Header := nil;
  Records := nil;
  if Result = ModuleLoaded then
  begin
    Header := InitTable(Work, Records);
    if (Header = nil) or not EntriesAreInside(Work, Header, Records) then
    begin
      Result := ModuleBadEntries;
      SayRefused(Name, Result, nil);
    end;
  end;
  if (Result = ModuleLoaded) and not ProtectRegions(Work) then
  begin
    Result := ModuleProtectionFailed;
    SayRefused(Name, Result, nil);
  end;
  if Result <> ModuleLoaded then
  begin
    FreeWork(Work, False);
    ReleaseMutex(LoaderLock);
    Exit;
  end;

  Slot := ModuleCount;
  ZeroMemory(@Modules[Slot], SizeOf(Modules[Slot]));
  CopyText(@Modules[Slot].Info.Name[0], Name, ModuleNameLength);
  Modules[Slot].Info.Base := Work.Block;
  Modules[Slot].Info.Size := Work.Layout.TotalSize;
  Modules[Slot].Info.Signed := Work.Signed;
  Modules[Slot].Info.IsLibrary := Work.List.Modules[0].IsLibrary;
  Modules[Slot].Info.FromBootSet := FromBootSet;
  Modules[Slot].PageCount := Work.PageCount;
  Modules[Slot].ThunkBlock := Work.ThunkBlock;
  Modules[Slot].ThunkPages := Work.ThunkPages;
  Modules[Slot].LibraryExports := Work.LibraryExports;
  Modules[Slot].LibraryExportCount := Work.LibraryExportCount;
  Modules[Slot].Manifest := Work.Manifest;
  Modules[Slot].List := Work.List;
  { Before its first routine runs, so a fault in it is named. }
  ReadModuleSymbols(Work, Modules[Slot]);
  FullMemoryBarrier;
  Inc(ModuleCount);

  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite('linked ');
  DebugWrite(Name);
  DebugWrite(' at ');
  DebugWriteHex(Work.Block, 16);
  DebugWrite(', ');
  DebugWriteDecimal(Work.Layout.TotalSize div 1024);
  if Work.Signed then
    DebugWrite(' KiB, signature verified')
  else
    DebugWrite(' KiB, unsigned');
  if Modules[Slot].Info.IsLibrary then
  begin
    DebugWrite(', a library of ');
    DebugWriteDecimal(QWord(Work.LibraryExportCount));
    DebugWrite(' symbols');
  end;
  if FromBootSet then
    DebugWrite(', from the boot set');
  DebugWriteLine('');
  DebugEndMessage;

  { The units' initialization, then the entries: each registers its
    drivers or runs its stage's start routine now if the stage has
    passed (every stage ran at boot already for a module from the
    system volume), else when its stage comes (the boot set's). }
  FirstDriver := DeviceDriverCount;
  EntryCount := 0;
  DeferredCount := 0;
  for Index := 0 to LongInt(Header^.Count) - 1 do
    if Records[Index].Kind = InitKindUnitInitialization then
      TModuleRoutine(Pointer(Records[Index].Routine))();
  for Index := 0 to LongInt(Header^.Count) - 1 do
    if Records[Index].Kind = InitKindEntry then
    begin
      Inc(EntryCount);
      Deferred := PDeferredEntry(AllocateKernelMemory(SizeOf(TDeferredEntry)));
      if Deferred <> nil then
      begin
        Deferred^.Slot := Slot;
        Deferred^.Routine := Records[Index].Routine;
        if DeferDriverStartup(TDriverStartupStage(Records[Index].Stage), @RunDeferredEntry, Deferred) then
        begin
          Inc(DeferredCount);
          Continue;
        end;
        FreeKernelMemory(Deferred);
      end;
      TModuleRoutine(Pointer(Records[Index].Routine))();
    end;
  Modules[Slot].Info.EntryCount := EntryCount;
  Inc(Modules[Slot].Info.DriverCount, DeviceDriverCount - FirstDriver);
  CheckRulesAgainstManifest(Name, Modules[Slot].List, FirstDriver);
  if DeferredCount > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('modules');
    DebugWrite(Name);
    DebugWrite(': ');
    DebugWriteDecimal(QWord(DeferredCount));
    DebugWriteLine(' entries wait for their start stages');
    DebugEndMessage;
  end;
  FreeWork(Work, True);
  ReleaseMutex(LoaderLock);
  Result := ModuleLoaded;
end;

function LoadModuleFromMemory(Name: PChar; Contents: PByte; Size: QWord): TModuleLoadStatus;
begin
  Result := LoadModule(Name, Contents, Size, False);
end;

function LoadBootSetModule(Name: PChar; Contents: PByte; Size: QWord): TModuleLoadStatus;
begin
  Result := LoadModule(Name, Contents, Size, True);
end;

end.
