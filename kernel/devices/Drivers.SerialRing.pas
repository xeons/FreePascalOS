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
  A ring of bytes for a serial port: what arrived and waits to be read,
  or what was written and waits to be sent.

  The capacity is a power of two and the two positions run freely (they
  wrap at 2^32, the difference is the count), so a full ring and an
  empty one are told apart without a spare byte. The ring takes no lock:
  the driver holds its port's lock around every call (the interrupt
  handler fills or empties one side, readers and writers the other).
  Plain Pascal, checked on the host (make serial-port-test).
}
unit Drivers.SerialRing;

{$mode objfpc}
{$pointermath on}

interface

const
  { Received bytes: about 0.7 s at 115200 baud before anything is lost
    when nobody reads. }
  SerialReceiveRingCapacity = 8192;
  SerialTransmitRingCapacity = 4096;
  { The largest capacity a ring is given (the array's size). }
  MaximumSerialRingCapacity = SerialReceiveRingCapacity;

type
  PSerialRing = ^TSerialRing;
  TSerialRing = record
    { A power of two, at most MaximumSerialRingCapacity. }
    Capacity: LongWord;
    { Where the next byte is taken from, and where the next one goes. }
    ReadPosition: LongWord;
    WritePosition: LongWord;
    Data: array[0..MaximumSerialRingCapacity - 1] of Byte;
  end;

{ Capacity must be a power of two up to MaximumSerialRingCapacity
  (otherwise the largest is used). }
procedure InitializeSerialRing(out Ring: TSerialRing; Capacity: LongWord);
procedure ClearSerialRing(var Ring: TSerialRing);
function SerialRingCount(constref Ring: TSerialRing): LongWord;
function SerialRingFree(constref Ring: TSerialRing): LongWord;
function SerialRingIsEmpty(constref Ring: TSerialRing): Boolean;
function SerialRingIsFull(constref Ring: TSerialRing): Boolean;
{ False (nothing changes) if the ring is full. }
function PutSerialByte(var Ring: TSerialRing; Value: Byte): Boolean;
{ False if the ring is empty. }
function TakeSerialByte(var Ring: TSerialRing; out Value: Byte): Boolean;
{ Copies up to Count bytes in (as many as fit) and returns how many. }
function PutSerialBytes(var Ring: TSerialRing; Source: PByte; Count: LongWord): LongWord;
{ Copies up to Count bytes out (as many as wait) and returns how many. }
function TakeSerialBytes(var Ring: TSerialRing; Destination: PByte; Count: LongWord): LongWord;

implementation

function IsPowerOfTwo(Value: LongWord): Boolean;
begin
  Result := (Value <> 0) and ((Value and (Value - 1)) = 0);
end;

procedure InitializeSerialRing(out Ring: TSerialRing; Capacity: LongWord);
begin
  if not IsPowerOfTwo(Capacity) or (Capacity > MaximumSerialRingCapacity) then
    Capacity := MaximumSerialRingCapacity;
  Ring.Capacity := Capacity;
  Ring.ReadPosition := 0;
  Ring.WritePosition := 0;
end;

procedure ClearSerialRing(var Ring: TSerialRing);
begin
  Ring.ReadPosition := Ring.WritePosition;
end;

function SerialRingCount(constref Ring: TSerialRing): LongWord;
begin
  { Unsigned arithmetic: right across the wrap at 2^32. }
{$push}{$q-}{$r-}
  Result := Ring.WritePosition - Ring.ReadPosition;
{$pop}
end;

function SerialRingFree(constref Ring: TSerialRing): LongWord;
begin
  Result := Ring.Capacity - SerialRingCount(Ring);
end;

function SerialRingIsEmpty(constref Ring: TSerialRing): Boolean;
begin
  Result := Ring.WritePosition = Ring.ReadPosition;
end;

function SerialRingIsFull(constref Ring: TSerialRing): Boolean;
begin
  Result := SerialRingCount(Ring) >= Ring.Capacity;
end;

procedure AdvancePosition(var Position: LongWord; Count: LongWord); inline;
begin
{$push}{$q-}{$r-}
  Position := Position + Count;
{$pop}
end;

function PutSerialByte(var Ring: TSerialRing; Value: Byte): Boolean;
begin
  Result := not SerialRingIsFull(Ring);
  if not Result then
    Exit;
  Ring.Data[Ring.WritePosition and (Ring.Capacity - 1)] := Value;
  AdvancePosition(Ring.WritePosition, 1);
end;

function TakeSerialByte(var Ring: TSerialRing; out Value: Byte): Boolean;
begin
  Value := 0;
  Result := not SerialRingIsEmpty(Ring);
  if not Result then
    Exit;
  Value := Ring.Data[Ring.ReadPosition and (Ring.Capacity - 1)];
  AdvancePosition(Ring.ReadPosition, 1);
end;

function Smaller(First, Second: LongWord): LongWord;
begin
  if First < Second then
    Result := First
  else
    Result := Second;
end;

function PutSerialBytes(var Ring: TSerialRing; Source: PByte; Count: LongWord): LongWord;
var
  Offset: LongWord;
  Piece: LongWord;
begin
  Result := Smaller(Count, SerialRingFree(Ring));
  { At most two pieces: up to the end of the array, then from its start. }
  Count := Result;
  while Count > 0 do
  begin
    Offset := Ring.WritePosition and (Ring.Capacity - 1);
    Piece := Smaller(Count, Ring.Capacity - Offset);
    Move(Source^, Ring.Data[Offset], Piece);
    Inc(Source, Piece);
    Dec(Count, Piece);
    AdvancePosition(Ring.WritePosition, Piece);
  end;
end;

function TakeSerialBytes(var Ring: TSerialRing; Destination: PByte; Count: LongWord): LongWord;
var
  Offset: LongWord;
  Piece: LongWord;
begin
  Result := Smaller(Count, SerialRingCount(Ring));
  Count := Result;
  while Count > 0 do
  begin
    Offset := Ring.ReadPosition and (Ring.Capacity - 1);
    Piece := Smaller(Count, Ring.Capacity - Offset);
    Move(Ring.Data[Offset], Destination^, Piece);
    Inc(Destination, Piece);
    Dec(Count, Piece);
    AdvancePosition(Ring.ReadPosition, Piece);
  end;
end;

end.
