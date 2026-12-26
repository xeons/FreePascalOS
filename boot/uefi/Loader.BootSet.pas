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
  The boot set (docs/architecture/boot-set.md): the driver modules the
  system volume and the first input need (storage, USB, PS/2), read
  with the kernel so that the kernel can link them before it has any
  disk, as a Linux boot loader hands over an initramfs and NT's loads
  the boot-start drivers.

  \FreePascalOS\boot\boot-set names them, one "module NAME" line each,
  in the order the kernel links them (the build writes it from
  kernel/modules.list; other lines are skipped). A "machine" line says
  the set was written for this machine (by the installer and the driver
  service, from the devices it has): the build's other boot modules are
  left out, not missing. The kernel option bootset=NAME (the installed
  system's boot menu choice bootset=generic) reads
  \FreePascalOS\boot\boot-set.NAME instead, and boot-set when there
  is no such file. Each is read from
  \FreePascalOS\boot\NAME.fmod into pages of the loader's boot module
  memory type, which the memory map reports as MemoryRegionBootModules,
  and listed in the boot information whether it was read or not, so the
  kernel can say what is missing. A network boot takes the boot set
  from the server (FreePascalOS/boot/), and the boot volume's when the
  server has none.

  The loader checks only that a file is an ELF relocatable object of
  this machine: the signature is the kernel's to check (one verifier,
  the module loader's), as Linux's boot loaders leave an initramfs's
  modules to the kernel. A module that is missing or no module is
  named on the screen, and the loader waits a moment so it can be read
  before the kernel's console takes the screen.
}
unit Loader.BootSet;

{$mode objfpc}
{$pointermath on}

interface

uses
  Boot.Information;

{ Reads the boot set into BootInformation (BootSetState, BootModules);
  FromNetwork: from the network boot's server first. }
procedure LoadBootSet(var BootInformation: TBootInformation; FromNetwork: Boolean);

implementation

uses
  Uefi.Base,
  Uefi.TextOutput,
  Runtime.Memory,
  Runtime.Text,
  Loader.Firmware,
  Loader.Console,
  Loader.FileLoading,
  Loader.NetworkBoot,
  Loader.Options,
  Loader.Arch.Handoff;

const
  BootSetPath = '\FreePascalOS\boot\boot-set';
  BootFolderPath = '\FreePascalOS\boot\';
  NetworkBootSetPath = 'FreePascalOS/boot/boot-set';
  NetworkBootFolderPath = 'FreePascalOS/boot/';
  ModuleSuffix = '.fmod';
  MaximumBootSetBytes = 64 * 1024;
  { How long the screen shows a boot set with a problem. }
  ProblemDisplayMicroseconds = 3 * 1000 * 1000;
  MaximumModulePathLength = 128;
  BootSetOptionName = 'bootset';
  BootSetFileName = 'boot-set';
  MachineKeyword = 'machine';

  ElfTypeRelocatable = 1;
  ElfClass64 = 2;
  ElfDataLittleEndian = 1;
  ElfHeaderSize = 64;

var
  ProblemShown: Boolean;

function IsNameCharacter(Character: Char): Boolean;
begin
  Result := (Character in ['a'..'z']) or (Character in ['0'..'9']) or (Character = '-');
end;

{ True if Contents (Size bytes) begins as an ELF relocatable object of
  this machine: what a module is (Modules.ElfImage checks the rest). }
function IsModuleFile(Contents: PByte; Size: QWord): Boolean;
var
  FileType: Word;
  Machine: Word;
begin
  Result := False;
  if (Contents = nil) or (Size < ElfHeaderSize) then
    Exit;
  if (Contents[0] <> $7F) or (Contents[1] <> Ord('E')) or (Contents[2] <> Ord('L')) or (Contents[3] <> Ord('F')) or
     (Contents[4] <> ElfClass64) or (Contents[5] <> ElfDataLittleEndian) then
    Exit;
  FileType := Word(Contents[16]) or (Word(Contents[17]) shl 8);
  Machine := Word(Contents[18]) or (Word(Contents[19]) shl 8);
  Result := (FileType = ElfTypeRelocatable) and (Machine = KernelElfMachine);
end;

procedure ShowProblem(Name: PChar; Text: PChar; Status: TEfiStatus);
begin
  ProblemShown := True;
  SetConsoleColor(EfiTextColorLightRed);
  PrintText('Boot set: ');
  PrintText(Name);
  PrintText(': ');
  PrintText(Text);
  if Status <> EfiSuccess then
  begin
    PrintText(' (');
    PrintStatus(Status);
    PrintText(')');
  end;
  PrintLine('');
  SetConsoleColor(EfiTextColorLightGray);
end;

{ Folder, Name and the module suffix, into Path (MaximumModulePathLength). }
procedure BuildModulePath(Folder: PChar; Name: PChar; Path: PChar);
var
  Length: PtrUInt;
begin
  CopyText(Path, Folder, MaximumModulePathLength);
  Length := TextLength(Path);
  CopyText(Path + Length, Name, MaximumModulePathLength - Length);
  Length := TextLength(Path);
  CopyText(Path + Length, ModuleSuffix, MaximumModulePathLength - Length);
end;

{ Reads one module of the set into Module, from the server when
  FromNetwork (the boot volume's when the server has no such file). }
procedure ReadModule(var Module: TBootModule; FromNetwork: Boolean);
var
  Path: array[0..MaximumModulePathLength - 1] of Char;
  ModuleFile: TLoadedFile;
  Status: TEfiStatus;
begin
  Status := EfiNotFound;
  if FromNetwork then
  begin
    BuildModulePath(NetworkBootFolderPath, @Module.Name[0], @Path[0]);
    Status := FetchNetworkBootFile(@Path[0], LoaderMemoryTypeBootModules, ModuleFile);
  end;
  if Status = EfiNotFound then
  begin
    BuildModulePath(BootFolderPath, @Module.Name[0], @Path[0]);
    Status := LoadFileFromBootVolumeAs(@Path[0], LoaderMemoryTypeBootModules, ModuleFile);
  end;
  Module.FirmwareStatus := LongWord(Status and $FFFFFFFF);
  if Status = EfiNotFound then
  begin
    Module.State := BootModuleMissing;
    ShowProblem(@Module.Name[0], 'not on the boot volume, skipped', Status);
    Exit;
  end;
  if Status = EfiOutOfResources then
  begin
    Module.State := BootModuleNoMemory;
    ShowProblem(@Module.Name[0], 'no memory for it, skipped', Status);
    Exit;
  end;
  if EfiIsError(Status) then
  begin
    Module.State := BootModuleUnreadable;
    ShowProblem(@Module.Name[0], 'cannot be read, skipped', Status);
    Exit;
  end;
  Module.FirmwareStatus := 0;
  if not IsModuleFile(ModuleFile.Contents, ModuleFile.SizeInBytes) then
  begin
    ReleaseLoadedFile(ModuleFile);
    Module.State := BootModuleNotModule;
    ShowProblem(@Module.Name[0], 'not a module of this machine, skipped', EfiSuccess);
    Exit;
  end;
  Module.State := BootModuleRead;
  Module.PhysicalBase := QWord(ModuleFile.Contents);
  Module.SizeInBytes := ModuleFile.SizeInBytes;
end;

procedure AppendTo(Destination: PChar; Capacity: PtrUInt; Text: PChar);
var
  Length: PtrUInt;
begin
  Length := TextLength(Destination);
  while (Text^ <> #0) and (Length + 1 < Capacity) do
  begin
    Destination[Length] := Text^;
    Inc(Length);
    Inc(Text);
  end;
  Destination[Length] := #0;
end;

{ True if Text[Start, Finish) is Word, maybe followed by blanks. }
function IsWord(Text: PChar; Start, Finish: QWord; Word: PChar): Boolean;
var
  Length: QWord;
begin
  Length := 0;
  while Word[Length] <> #0 do
  begin
    if (Start + Length >= Finish) or (Text[Start + Length] <> Word[Length]) then
      Exit(False);
    Inc(Length);
  end;
  Inc(Start, Length);
  while (Start < Finish) and (Text[Start] in [' ', #9, #13]) do
    Inc(Start);
  Result := Start = Finish;
end;

{ The modules the boot-set file names, into BootInformation, unread. }
procedure ParseBootSet(var BootInformation: TBootInformation; Text: PChar; Size: QWord);
var
  Position: QWord;
  LineStart: QWord;
  WordStart: QWord;
  Length: QWord;
  Module: PBootModule;
  Valid: Boolean;
begin
  Position := 0;
  while Position < Size do
  begin
    LineStart := Position;
    while (Position < Size) and (Text[Position] <> #10) do
      Inc(Position);
    { The line is Text[LineStart .. Position - 1]: "module NAME". }
    WordStart := LineStart;
    while (WordStart < Position) and (Text[WordStart] in [' ', #9, #13]) do
      Inc(WordStart);
    if IsWord(Text, WordStart, Position, MachineKeyword) then
      BootInformation.BootSetKind := BootSetKindMachine
    else if (Position - WordStart > 7) and (Text[WordStart] = 'm') and (Text[WordStart + 1] = 'o') and
       (Text[WordStart + 2] = 'd') and (Text[WordStart + 3] = 'u') and (Text[WordStart + 4] = 'l') and
       (Text[WordStart + 5] = 'e') and (Text[WordStart + 6] in [' ', #9]) then
    begin
      WordStart := WordStart + 7;
      while (WordStart < Position) and (Text[WordStart] in [' ', #9]) do
        Inc(WordStart);
      Length := 0;
      Valid := True;
      while (WordStart + Length < Position) and not (Text[WordStart + Length] in [' ', #9, #13]) do
      begin
        if not IsNameCharacter(Text[WordStart + Length]) then
          Valid := False;
        Inc(Length);
      end;
      if not Valid or (Length = 0) or (Length >= BootModuleNameLength) then
      begin
        ProblemShown := True;
        PrintLine('Boot set: a line names no module, skipped');
      end
      else if BootInformation.BootModuleCount >= MaximumBootModules then
        BootInformation.BootSetState := BootSetTooManyModules
      else
      begin
        Module := @BootInformation.BootModules[BootInformation.BootModuleCount];
        ZeroMemory(Module, SizeOf(TBootModule));
        CopyMemory(@Module^.Name[0], @Text[WordStart], Length);
        Module^.Name[Length] := #0;
        Inc(BootInformation.BootModuleCount);
      end;
    end;
    Inc(Position);
  end;
end;

{ The boot-set file, from the server when FromNetwork and it has one;
  bootset=NAME's boot-set.NAME first (its name in BootSetFileName). }
function ReadBootSetFile(var BootInformation: TBootInformation; FromNetwork: Boolean;
  out SetFile: TLoadedFile): TEfiStatus;
var
  Chosen: array[0..BootSetFileNameLength - 1] of Char;
  Path: array[0..MaximumModulePathLength - 1] of Char;
  Index: PtrUInt;
  Valid: Boolean;
begin
  Result := EfiNotFound;
  CopyText(@BootInformation.BootSetFileName[0], BootSetFileName, BootSetFileNameLength);
  if FindOptionValue(@BootInformation.CommandLine[0], BootSetOptionName, @Chosen[0], SizeOf(Chosen) - 10) and
     (Chosen[0] <> #0) then
  begin
    Valid := True;
    Index := 0;
    while Chosen[Index] <> #0 do
    begin
      if not IsNameCharacter(Chosen[Index]) then
        Valid := False;
      Inc(Index);
    end;
    if Valid then
    begin
      CopyText(@BootInformation.BootSetFileName[0], BootSetFileName, BootSetFileNameLength);
      AppendTo(@BootInformation.BootSetFileName[0], BootSetFileNameLength, '.');
      AppendTo(@BootInformation.BootSetFileName[0], BootSetFileNameLength, @Chosen[0]);
      if FromNetwork then
      begin
        CopyText(@Path[0], NetworkBootFolderPath, SizeOf(Path));
        AppendTo(@Path[0], SizeOf(Path), @BootInformation.BootSetFileName[0]);
        Result := FetchNetworkBootFile(@Path[0], TemporaryFileMemory, SetFile);
      end;
      if Result = EfiNotFound then
      begin
        CopyText(@Path[0], BootFolderPath, SizeOf(Path));
        AppendTo(@Path[0], SizeOf(Path), @BootInformation.BootSetFileName[0]);
        Result := LoadFileFromBootVolume(@Path[0], SetFile);
      end;
      if Result <> EfiNotFound then
      begin
        PrintText('Boot set: ');
        PrintText(@Path[0]);
        PrintLine(' (bootset=)');
        Exit;
      end;
    end;
    ProblemShown := True;
    SetConsoleColor(EfiTextColorLightRed);
    PrintText('Boot set: bootset=');
    PrintText(@Chosen[0]);
    PrintLine(' names no boot set on the boot volume: reading boot-set');
    SetConsoleColor(EfiTextColorLightGray);
    CopyText(@BootInformation.BootSetFileName[0], BootSetFileName, BootSetFileNameLength);
  end;
  if FromNetwork then
  begin
    Result := FetchNetworkBootFile(NetworkBootSetPath, TemporaryFileMemory, SetFile);
    if Result = EfiNotFound then
      PrintLine('Boot set: none on the server, using the boot volume''s');
  end;
  if Result = EfiNotFound then
    Result := LoadFileFromBootVolume(BootSetPath, SetFile);
end;

procedure LoadBootSet(var BootInformation: TBootInformation; FromNetwork: Boolean);
var
  SetFile: TLoadedFile;
  Status: TEfiStatus;
  Index: LongWord;
  Read: LongWord;
  Bytes: QWord;
begin
  ProblemShown := False;
  BootInformation.BootSetState := BootSetNotFound;
  BootInformation.BootModuleCount := 0;
  BootInformation.BootSetKind := BootSetKindGeneric;
  Status := ReadBootSetFile(BootInformation, FromNetwork, SetFile);
  if Status = EfiNotFound then
  begin
    { A kernel with every driver built in has an empty boot set, not
      none: so this is a boot volume that lost its file. }
    SetConsoleColor(EfiTextColorLightRed);
    PrintLine('Boot set: no ' + BootSetPath + ': the kernel starts with its built-in drivers only');
    SetConsoleColor(EfiTextColorLightGray);
    FirmwareBootServices^.Stall(ProblemDisplayMicroseconds);
    Exit;
  end;
  if EfiIsError(Status) or (SetFile.SizeInBytes > MaximumBootSetBytes) then
  begin
    BootInformation.BootSetState := BootSetUnreadable;
    if not EfiIsError(Status) then
      ReleaseLoadedFile(SetFile);
    PrintErrorAndStatus('the boot set ' + BootSetPath + ' cannot be read: the kernel starts with its built-in ' +
      'drivers only', Status);
    FirmwareBootServices^.Stall(ProblemDisplayMicroseconds);
    Exit;
  end;
  BootInformation.BootSetState := BootSetRead;
  ParseBootSet(BootInformation, PChar(SetFile.Contents), SetFile.SizeInBytes);
  ReleaseLoadedFile(SetFile);
  if BootInformation.BootSetState = BootSetTooManyModules then
  begin
    ProblemShown := True;
    PrintLine('Boot set: more modules than the loader takes; the rest are skipped');
  end;

  Read := 0;
  Bytes := 0;
  Index := 0;
  while Index < BootInformation.BootModuleCount do
  begin
    ReadModule(BootInformation.BootModules[Index], FromNetwork);
    if BootInformation.BootModules[Index].State = BootModuleRead then
    begin
      Inc(Read);
      Inc(Bytes, BootInformation.BootModules[Index].SizeInBytes);
    end;
    Inc(Index);
  end;
  PrintText('Boot set: ');
  if BootInformation.BootSetKind = BootSetKindMachine then
    PrintText('this machine''s, ');
  PrintDecimal(Read);
  PrintText(' of ');
  PrintDecimal(BootInformation.BootModuleCount);
  PrintText(' modules read, ');
  PrintDecimal(Bytes div 1024);
  PrintLine(' KiB');
  if ProblemShown then
    FirmwareBootServices^.Stall(ProblemDisplayMicroseconds);
end;

end.
