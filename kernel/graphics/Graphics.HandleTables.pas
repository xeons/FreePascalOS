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
  The handles a graphics file gives its buffer objects and sync objects
  (and a device its mode objects): small numbers from 1, the lowest free
  one first, each naming a pointer - what Linux's IDR does for GEM.

  Two levels: a directory of chunk pointers, each chunk of 256 entries
  made when a handle first reaches it (through the table's allocator, so
  the host test can give its own) and kept until the table goes; at
  most 65535 handles. A hint keeps the number below which every handle
  is in use, so finding a free one skips the full start.

  No locking: the caller holds its own lock. Pure logic, tested on the
  host (tools/GraphicsLogicTest).
}
unit Graphics.HandleTables;

{$mode objfpc}

interface

const
  HandleChunkEntries = 256;
  HandleDirectoryEntries = 256;
  MaximumGraphicsHandle = HandleChunkEntries * HandleDirectoryEntries - 1;

type
  THandleChunkAllocate = function(Bytes: QWord): Pointer;
  THandleChunkFree = procedure(Block: Pointer);

  PHandleChunk = ^THandleChunk;
  THandleChunk = record
    Entries: array[0..HandleChunkEntries - 1] of Pointer;
    Used: LongWord;
  end;

  THandleTable = record
    Chunks: array[0..HandleDirectoryEntries - 1] of PHandleChunk;
    { Every handle below this is in use. }
    FirstFreeHint: LongWord;
    Count: LongWord;
    Allocate: THandleChunkAllocate;
    Release: THandleChunkFree;
  end;

  { Called for each entry when the table is emptied. }
  THandleVisitor = procedure(Handle: LongWord; Value: Pointer; Context: Pointer);

procedure InitializeHandleTable(out Table: THandleTable; Allocate: THandleChunkAllocate;
  Release: THandleChunkFree);
{ A new handle for Value (not nil); 0 if the table is full or memory
  is short. }
function InsertGraphicsHandle(var Table: THandleTable; Value: Pointer): LongWord;
{ Value at exactly Handle, which must be free (a handle kept across a
  re-import); False if it is not. }
function InsertGraphicsHandleAt(var Table: THandleTable; Handle: LongWord; Value: Pointer): Boolean;
function LookupGraphicsHandle(const Table: THandleTable; Handle: LongWord): Pointer;
{ Frees Handle and returns what it named (nil if it was free). }
function RemoveGraphicsHandle(var Table: THandleTable; Handle: LongWord): Pointer;
{ The first handle that names Value (0: none). }
function FindGraphicsHandle(const Table: THandleTable; Value: Pointer): LongWord;
{ Calls Visitor for every handle, frees them all and the chunks. }
procedure EmptyHandleTable(var Table: THandleTable; Visitor: THandleVisitor; Context: Pointer);

implementation

uses
  Runtime.Memory;

procedure InitializeHandleTable(out Table: THandleTable; Allocate: THandleChunkAllocate;
  Release: THandleChunkFree);
begin
  ZeroMemory(@Table, SizeOf(Table));
  Table.FirstFreeHint := 1;
  Table.Allocate := Allocate;
  Table.Release := Release;
end;

function EntryOf(const Table: THandleTable; Handle: LongWord): PPointer;
var
  Chunk: PHandleChunk;
begin
  Result := nil;
  if (Handle = 0) or (Handle > MaximumGraphicsHandle) then
    Exit;
  Chunk := Table.Chunks[Handle div HandleChunkEntries];
  if Chunk <> nil then
    Result := @Chunk^.Entries[Handle mod HandleChunkEntries];
end;

function EnsureChunk(var Table: THandleTable; Handle: LongWord): PHandleChunk;
var
  Index: LongWord;
begin
  Index := Handle div HandleChunkEntries;
  Result := Table.Chunks[Index];
  if Result <> nil then
    Exit;
  Result := PHandleChunk(Table.Allocate(SizeOf(THandleChunk)));
  if Result = nil then
    Exit;
  ZeroMemory(@Result^, SizeOf(THandleChunk));
  Table.Chunks[Index] := Result;
end;

function InsertGraphicsHandleAt(var Table: THandleTable; Handle: LongWord; Value: Pointer): Boolean;
var
  Chunk: PHandleChunk;
begin
  Result := False;
  if (Value = nil) or (Handle = 0) or (Handle > MaximumGraphicsHandle) then
    Exit;
  Chunk := EnsureChunk(Table, Handle);
  if (Chunk = nil) or (Chunk^.Entries[Handle mod HandleChunkEntries] <> nil) then
    Exit;
  Chunk^.Entries[Handle mod HandleChunkEntries] := Value;
  Inc(Chunk^.Used);
  Inc(Table.Count);
  if Handle = Table.FirstFreeHint then
    Inc(Table.FirstFreeHint);
  Result := True;
end;

function InsertGraphicsHandle(var Table: THandleTable; Value: Pointer): LongWord;
var
  Handle: LongWord;
  Chunk: PHandleChunk;
begin
  Result := 0;
  if Value = nil then
    Exit;
  Handle := Table.FirstFreeHint;
  while Handle <= MaximumGraphicsHandle do
  begin
    Chunk := Table.Chunks[Handle div HandleChunkEntries];
    if (Chunk <> nil) and (Chunk^.Used = HandleChunkEntries) then
    begin
      { A full chunk: on to the next one. }
      Handle := (Handle div HandleChunkEntries + 1) * HandleChunkEntries;
      Continue;
    end;
    if (Chunk = nil) or (Chunk^.Entries[Handle mod HandleChunkEntries] = nil) then
    begin
      Table.FirstFreeHint := Handle;
      if InsertGraphicsHandleAt(Table, Handle, Value) then
        Result := Handle;
      Exit;
    end;
    Inc(Handle);
  end;
end;

function LookupGraphicsHandle(const Table: THandleTable; Handle: LongWord): Pointer;
var
  Entry: PPointer;
begin
  Entry := EntryOf(Table, Handle);
  if Entry = nil then
    Exit(nil);
  Result := Entry^;
end;

function RemoveGraphicsHandle(var Table: THandleTable; Handle: LongWord): Pointer;
var
  Entry: PPointer;
begin
  Result := nil;
  Entry := EntryOf(Table, Handle);
  if (Entry = nil) or (Entry^ = nil) then
    Exit;
  Result := Entry^;
  Entry^ := nil;
  Dec(Table.Chunks[Handle div HandleChunkEntries]^.Used);
  Dec(Table.Count);
  if Handle < Table.FirstFreeHint then
    Table.FirstFreeHint := Handle;
end;

function FindGraphicsHandle(const Table: THandleTable; Value: Pointer): LongWord;
var
  ChunkIndex: LongWord;
  EntryIndex: LongWord;
  Chunk: PHandleChunk;
begin
  Result := 0;
  if (Value = nil) or (Table.Count = 0) then
    Exit;
  for ChunkIndex := 0 to HandleDirectoryEntries - 1 do
  begin
    Chunk := Table.Chunks[ChunkIndex];
    if (Chunk = nil) or (Chunk^.Used = 0) then
      Continue;
    for EntryIndex := 0 to HandleChunkEntries - 1 do
      if Chunk^.Entries[EntryIndex] = Value then
        Exit(ChunkIndex * HandleChunkEntries + EntryIndex);
  end;
end;

procedure EmptyHandleTable(var Table: THandleTable; Visitor: THandleVisitor; Context: Pointer);
var
  ChunkIndex: LongWord;
  EntryIndex: LongWord;
  Chunk: PHandleChunk;
  Value: Pointer;
begin
  for ChunkIndex := 0 to HandleDirectoryEntries - 1 do
  begin
    Chunk := Table.Chunks[ChunkIndex];
    if Chunk = nil then
      Continue;
    for EntryIndex := 0 to HandleChunkEntries - 1 do
    begin
      Value := Chunk^.Entries[EntryIndex];
      if Value = nil then
        Continue;
      Chunk^.Entries[EntryIndex] := nil;
      if Assigned(Visitor) then
        Visitor(ChunkIndex * HandleChunkEntries + EntryIndex, Value, Context);
    end;
    Table.Chunks[ChunkIndex] := nil;
    Table.Release(Chunk);
  end;
  Table.Count := 0;
  Table.FirstFreeHint := 1;
end;

end.
