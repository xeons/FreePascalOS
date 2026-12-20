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
  The user log: the lines the log service hands the kernel (through
  /dev/userlog, Drivers.UserLogDevice), kept in memory until the boot
  log's thread (Io.BootLogFile) writes them to user-N.log beside
  boot-N.log, with the same N. So what programs logged reaches the disk
  the kernel's log reaches, the live medium's EFI system partition too,
  whose system volume keeps nothing.

  Each line is kept as "[  UPTIME] TEXT" and a line feed, the uptime
  when it came, as the boot log's lines are, so the two files can be read
  side by side. The lines go into a ring of UserLogBytes: a reader keeps
  the position (bytes since the boot) it wants next; when the ring went
  past it, it gets the oldest bytes kept and how many were lost.
}
unit Io.UserLog;

{$mode objfpc}
{$pointermath on}

interface

const
  UserLogBytes = 256 * 1024;
  { Longer lines are cut. }
  UserLogLineCapacity = 1024;

{ Keeps Length bytes of Text as lines, each with its uptime; a last line
  without a line feed is ended. }
procedure AppendUserLog(Text: PChar; Length: PtrUInt);

{ Copies the bytes from Position on (at most Capacity) into Buffer;
  their count. Position moves past them; Lost says how many bytes before
  them the ring no longer had. }
function ReadUserLog(var Position: QWord; Buffer: PChar; Capacity: PtrUInt; out Lost: QWord): PtrUInt;

{ The position after the last byte kept. }
function UserLogEnd: QWord;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Hal.Platform;

const
  NanosecondsPerSecond = 1000000000;
  NanosecondsPerMicrosecond = 1000;
  PrefixCapacity = 32;

var
  Ring: array[0..UserLogBytes - 1] of Char;
  { Bytes kept since the boot: the next one goes to Ring[Total mod UserLogBytes]. }
  Total: QWord;
  { All zero at start: a free lock. }
  RingLock: TSpinLock;

{ "[    12.345678] ": the boot log's prefix; its length. }
function FormatUptime(Nanoseconds: QWord; Text: PChar): PtrUInt;
var
  Digits: TNumberText;
  Seconds: PChar;
  Padding: PtrUInt;
begin
  Result := 0;
  Seconds := FormatDecimal(Nanoseconds div NanosecondsPerSecond, Digits);
  Text[Result] := '[';
  Inc(Result);
  for Padding := TextLength(Seconds) to 4 do
  begin
    Text[Result] := ' ';
    Inc(Result);
  end;
  CopyText(@Text[Result], Seconds, PrefixCapacity - Result);
  Inc(Result, TextLength(Seconds));
  Text[Result] := '.';
  Inc(Result);
  CopyText(@Text[Result], FormatUnsigned((Nanoseconds mod NanosecondsPerSecond) div NanosecondsPerMicrosecond, 10,
    6, Digits), PrefixCapacity - Result);
  Inc(Result, 6);
  Text[Result] := ']';
  Text[Result + 1] := ' ';
  Inc(Result, 2);
end;

{ With the lock held. }
procedure PutBytes(Bytes: PChar; Count: PtrUInt);
var
  Place: PtrUInt;
  First: PtrUInt;
begin
  while Count > 0 do
  begin
    Place := PtrUInt(Total mod UserLogBytes);
    First := UserLogBytes - Place;
    if First > Count then
      First := Count;
    CopyMemory(@Ring[Place], Bytes, First);
    Inc(Total, First);
    Inc(Bytes, First);
    Dec(Count, First);
  end;
end;

procedure AppendLine(Text: PChar; Length: PtrUInt);
var
  Line: array[0..PrefixCapacity + UserLogLineCapacity] of Char;
  Used: PtrUInt;
  PreviousLevel: TPriorityLevel;
begin
  if Length > UserLogLineCapacity then
    Length := UserLogLineCapacity;
  Used := FormatUptime(HalClockNanoseconds, @Line[0]);
  CopyMemory(@Line[Used], Text, Length);
  Inc(Used, Length);
  Line[Used] := #10;
  Inc(Used);
  PreviousLevel := AcquireSpinLock(RingLock);
  PutBytes(@Line[0], Used);
  ReleaseSpinLock(RingLock, PreviousLevel);
end;

procedure AppendUserLog(Text: PChar; Length: PtrUInt);
var
  Start: PtrUInt;
  Index: PtrUInt;
  LineEnd: PtrUInt;
begin
  Start := 0;
  Index := 0;
  while Index <= Length do
  begin
    if (Index = Length) or (Text[Index] = #10) then
    begin
      LineEnd := Index;
      if (LineEnd > Start) and (Text[LineEnd - 1] = #13) then
        Dec(LineEnd);
      { A last piece of nothing after the final line feed is no line. }
      if (Index < Length) or (LineEnd > Start) then
        AppendLine(@Text[Start], LineEnd - Start);
      Start := Index + 1;
    end;
    Inc(Index);
  end;
end;

function ReadUserLog(var Position: QWord; Buffer: PChar; Capacity: PtrUInt; out Lost: QWord): PtrUInt;
var
  PreviousLevel: TPriorityLevel;
  Oldest: QWord;
  Place: PtrUInt;
  First: PtrUInt;
begin
  Result := 0;
  Lost := 0;
  PreviousLevel := AcquireSpinLock(RingLock);
  if Total > UserLogBytes then
    Oldest := Total - UserLogBytes
  else
    Oldest := 0;
  if Position < Oldest then
  begin
    Lost := Oldest - Position;
    Position := Oldest;
  end;
  if Position < Total then
  begin
    if Total - Position < Capacity then
      Capacity := PtrUInt(Total - Position);
    while Result < Capacity do
    begin
      Place := PtrUInt(Position mod UserLogBytes);
      First := UserLogBytes - Place;
      if First > Capacity - Result then
        First := Capacity - Result;
      CopyMemory(@Buffer[Result], @Ring[Place], First);
      Inc(Result, First);
      Inc(Position, First);
    end;
  end;
  ReleaseSpinLock(RingLock, PreviousLevel);
end;

function UserLogEnd: QWord;
begin
  Result := Total;
end;

end.
