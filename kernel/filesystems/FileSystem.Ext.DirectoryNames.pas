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
  Names in ext folders: how a name asked for matches the names stored,
  and what a folder's name hash is computed over.

  In a case-insensitive folder (the case folding feature, utf8-12.1
  encoding, and the folder's casefold flag) names match when their case
  foldings (Runtime.CaseFold) are equal, and the hash is that of the
  folded name. A name that is not valid UTF-8 cannot be folded: it
  matches only itself, and its hash is that of its bytes (on a volume
  with strict encoding such names cannot be created there).
}
unit FileSystem.Ext.DirectoryNames;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  Runtime.CaseFold,
  FileSystem.Ext.Volume;

type
  { A name looked for in one folder. Its buffers are too large for a
    kernel stack, so keys come from the heap. }
  PNameKey = ^TNameKey;
  TNameKey = record
    Name: PByte;
    Length: LongWord;
    { Matched by folding: the folder folds case and the name folds. }
    MatchesFolded: Boolean;
    Folded: array[0..MaximumFoldedLength - 1] of Byte;
    FoldedLength: LongWord;
    { Where the names it is compared with are folded. }
    Scratch: array[0..MaximumFoldedLength - 1] of Byte;
    { A long no-key name of an encrypted folder (FileSystem.Encryption.
      PNoKeyName): names match it alone, by their first bytes and the
      digest of the rest. }
    NoKey: Pointer;
  end;

function DirectoryFoldsCase(Directory: PExtNode): Boolean;
{ ExactOnly: the name must match byte for byte, even in a folder that
  folds case (to remove one name of two that fold the same, as a rename
  that only changes case leaves for a moment). }
function OpenNameKey(Directory: PExtNode; Name: PByte; Length: LongWord; out Key: PNameKey;
  ExactOnly: Boolean = False): TFileSystemStatus;
procedure CloseNameKey(Key: PNameKey);
function NameKeyMatches(Key: PNameKey; Name: PByte; Length: LongWord): Boolean;
{ Whether Name may be added to Directory (strict encoding refuses what
  cannot be folded). }
function NameIsAcceptable(Directory: PExtNode; Name: PByte; Length: LongWord): Boolean;
{ The name hash of Name in Directory (with the folder's hash Version). }
function HashNameInDirectory(Directory: PExtNode; Version: Byte; Name: PByte; Length: LongWord;
  out Hash: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Encryption,
  FileSystem.Ext.Structures,
  FileSystem.Ext.DirectoryHash;

function DirectoryFoldsCase(Directory: PExtNode): Boolean;
begin
  Result := ExtVolumeOf(@Directory^.Common)^.FoldsCase and
    ((InodeRecord(Directory)^.Flags and InodeFlagCaseFold) <> 0);
end;

function OpenNameKey(Directory: PExtNode; Name: PByte; Length: LongWord; out Key: PNameKey;
  ExactOnly: Boolean): TFileSystemStatus;
begin
  Key := PNameKey(AllocateKernelMemory(SizeOf(TNameKey)));
  if Key = nil then
    Exit(StatusOutOfMemory);
  Key^.Name := Name;
  Key^.Length := Length;
  Key^.NoKey := nil;
  Key^.MatchesFolded := not ExactOnly and DirectoryFoldsCase(Directory) and
    FoldUtf8(Name, Length, @Key^.Folded[0], MaximumFoldedLength, Key^.FoldedLength);
  Result := StatusSuccess;
end;

procedure CloseNameKey(Key: PNameKey);
begin
  if Key <> nil then
    FreeKernelMemory(Key);
end;

function NameKeyMatches(Key: PNameKey; Name: PByte; Length: LongWord): Boolean;
var
  FoldedLength: LongWord;
begin
  if Key^.NoKey <> nil then
    Exit(NoKeyNameMatches(PNoKeyName(Key^.NoKey)^, Name, Length));
  if (Length = Key^.Length) and MemoryIsEqual(Name, Key^.Name, Length) then
    Exit(True);
  if not Key^.MatchesFolded then
    Exit(False);
  Result := FoldUtf8(Name, Length, @Key^.Scratch[0], MaximumFoldedLength, FoldedLength) and
    (FoldedLength = Key^.FoldedLength) and MemoryIsEqual(@Key^.Scratch[0], @Key^.Folded[0], FoldedLength);
end;

function NameIsAcceptable(Directory: PExtNode; Name: PByte; Length: LongWord): Boolean;
var
  Key: PNameKey;
begin
  if not DirectoryFoldsCase(Directory) or not ExtVolumeOf(@Directory^.Common)^.FoldingIsStrict then
    Exit(True);
  if OpenNameKey(Directory, Name, Length, Key) <> StatusSuccess then
    Exit(False);
  Result := Key^.MatchesFolded;
  CloseNameKey(Key);
end;

function HashNameInDirectory(Directory: PExtNode; Version: Byte; Name: PByte; Length: LongWord;
  out Hash: LongWord): Boolean;
var
  Ext: PExtVolume;
  Key: PNameKey;
  Minor: LongWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if not DirectoryFoldsCase(Directory) then
    Exit(ComputeDirectoryHash(Version, Ext^.HashSeed, nil, Name, Length, Hash, Minor));
  Hash := 0;
  if OpenNameKey(Directory, Name, Length, Key) <> StatusSuccess then
    Exit(False);
  if Key^.MatchesFolded then
    Result := ComputeDirectoryHash(Version, Ext^.HashSeed, nil, @Key^.Folded[0], Key^.FoldedLength, Hash, Minor)
  else
    Result := ComputeDirectoryHash(Version, Ext^.HashSeed, nil, Name, Length, Hash, Minor);
  CloseNameKey(Key);
end;

end.
