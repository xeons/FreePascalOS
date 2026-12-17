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
  Inode times on ext: 32 seconds in the classic fields and, in inodes
  with room for the extra fields (ext4, 256-byte inodes), the
  nanoseconds and two more bits of seconds (the "epoch": times up to
  2446) in an extra field per time.

  The driver stamps the wall clock's time to the nanosecond.
}
unit FileSystem.Ext.Times;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Ext.Volume;

type
  TInodeTime = (InodeTimeAccess, InodeTimeChange, InodeTimeModification, InodeTimeCreation);

{ Stores a time; the extra field (if the inode has it) gets the
  nanoseconds and the epoch bits. }
procedure StoreInodeTime(Node: PExtNode; Which: TInodeTime; Seconds: Int64; Nanoseconds: LongWord);
{ The wall clock's time now. }
procedure CurrentTime(out Seconds: Int64; out Nanoseconds: LongWord);
{ Stores the time now. }
procedure StoreTimeNow(Node: PExtNode; Which: TInodeTime);

implementation

uses
  Kernel.WallClock,
  FileSystem.Ext.Structures;

const
  BaseOffsets: array[TInodeTime] of LongWord = ($08, $0C, $10, InodeCreationTimeOffset);
  ExtraOffsets: array[TInodeTime] of LongWord = ($8C, $84, $88, $94);

{ The inode has the field at FieldOffset (4 bytes): all have the
  classic ones; the others lie in the extra area its size covers. }
function InodeHasField(Node: PExtNode; FieldOffset: LongWord): Boolean;
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  if FieldOffset + 4 <= GoodOldInodeSize then
    Exit(True);
  Result := (Ext^.InodeSize > GoodOldInodeSize) and
    (GoodOldInodeSize + LongWord(PWord(@Node^.InodeBytes[InodeExtraSizeOffset])^) >= FieldOffset + 4);
end;

procedure StoreInodeTime(Node: PExtNode; Which: TInodeTime; Seconds: Int64; Nanoseconds: LongWord);
var
  Epoch: LongWord;
begin
  if not InodeHasField(Node, BaseOffsets[Which]) then
    Exit;
  PLongWord(@Node^.InodeBytes[BaseOffsets[Which]])^ := LongWord(Seconds);
  if not InodeHasField(Node, ExtraOffsets[Which]) then
    Exit;
  { The classic field is signed: the epoch counts 2^32 seconds from it. }
  Epoch := LongWord((Seconds - Int64(LongInt(LongWord(Seconds)))) shr 32) and 3;
  if Nanoseconds >= NanosecondsPerSecond then
    Nanoseconds := 0;
  PLongWord(@Node^.InodeBytes[ExtraOffsets[Which]])^ := (Nanoseconds shl 2) or Epoch;
end;

procedure CurrentTime(out Seconds: Int64; out Nanoseconds: LongWord);
var
  Now: Int64;
begin
  Now := WallClockNanoseconds;
  if Now < 0 then
    Now := 0;
  Seconds := Now div NanosecondsPerSecond;
  Nanoseconds := LongWord(Now mod NanosecondsPerSecond);
end;

procedure StoreTimeNow(Node: PExtNode; Which: TInodeTime);
var
  Seconds: Int64;
  Nanoseconds: LongWord;
begin
  CurrentTime(Seconds, Nanoseconds);
  StoreInodeTime(Node, Which, Seconds, Nanoseconds);
end;

end.
