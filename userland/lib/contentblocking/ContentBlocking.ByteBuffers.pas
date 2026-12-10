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
  Growing byte buffers for building the filter image, and a string pool
  that stores each short string once.
}
unit ContentBlocking.ByteBuffers;

{$mode objfpc}
{$H+}
{$modeswitch advancedrecords}

interface

uses
  ContentBlocking.ImageFormat;

type
  TByteBuffer = record
    Bytes: array of Byte;
    Count: PtrUInt;
    procedure Clear;
    procedure Reserve(Extra: PtrUInt);
    { Appends Size bytes and gives where they start. }
    function Append(const Data; Size: PtrUInt): PtrUInt;
    function AppendZeros(Size: PtrUInt): PtrUInt;
    procedure Align;
    function At(Offset: PtrUInt): Pointer; inline;
  end;

  TStringPool = class
  private type
    TPoolSlot = record
      Hash: QWord;
      Text: TImageString;
    end;
  private
    FSlots: array of TPoolSlot;
    FUsed: Integer;
    procedure Grow;
    function Store(const Text: string): TImageString;
  public
    Buffer: TByteBuffer;
    constructor Create;
    { Short strings (domains, patterns, selectors) are shared; long ones
      (most raw filters) are stored as they come. }
    function Add(const Text: string): TImageString;
    function AddUnique(const Text: string): TImageString;
    function Get(constref Ref: TImageString): string;
  end;

implementation

uses
  ContentBlocking.Hashing;

procedure TByteBuffer.Clear;
begin
  Bytes := nil;
  Count := 0;
end;

procedure TByteBuffer.Reserve(Extra: PtrUInt);
var
  Capacity: PtrUInt;
begin
  if Count + Extra <= PtrUInt(Length(Bytes)) then
    Exit;
  Capacity := Length(Bytes) * 2;
  if Capacity < 4096 then
    Capacity := 4096;
  while Capacity < Count + Extra do
    Capacity := Capacity * 2;
  SetLength(Bytes, Capacity);
end;

function TByteBuffer.Append(const Data; Size: PtrUInt): PtrUInt;
begin
  Reserve(Size);
  Result := Count;
  if Size > 0 then
    Move(Data, Bytes[Count], Size);
  Inc(Count, Size);
end;

function TByteBuffer.AppendZeros(Size: PtrUInt): PtrUInt;
begin
  Reserve(Size);
  Result := Count;
  if Size > 0 then
    FillChar(Bytes[Count], Size, 0);
  Inc(Count, Size);
end;

procedure TByteBuffer.Align;
begin
  AppendZeros(AlignedSize(Count) - Count);
end;

function TByteBuffer.At(Offset: PtrUInt): Pointer;
begin
  Result := @Bytes[Offset];
end;

constructor TStringPool.Create;
begin
  inherited Create;
  SetLength(FSlots, 1 shl 16);
  { Offset 0 is the empty string. }
  Buffer.AppendZeros(8);
end;

procedure TStringPool.Grow;
var
  Old: array of TPoolSlot;
  Index: Integer;
  Mask, Place: PtrUInt;
begin
  Old := FSlots;
  FSlots := nil;
  SetLength(FSlots, Length(Old) * 2);
  Mask := Length(FSlots) - 1;
  for Index := 0 to High(Old) do
    if Old[Index].Hash <> 0 then
    begin
      Place := Old[Index].Hash and Mask;
      while FSlots[Place].Hash <> 0 do
        Place := (Place + 1) and Mask;
      FSlots[Place] := Old[Index];
    end;
end;

function TStringPool.Store(const Text: string): TImageString;
begin
  Result.Length := Length(Text);
  if Text = '' then
    Result.Offset := 0
  else
    Result.Offset := Buffer.Append(Text[1], Length(Text));
end;

function TStringPool.AddUnique(const Text: string): TImageString;
begin
  Result := Store(Text);
end;

function TStringPool.Add(const Text: string): TImageString;
var
  Hash: QWord;
  Mask, Place: PtrUInt;
begin
  if Text = '' then
  begin
    Result.Offset := 0;
    Result.Length := 0;
    Exit;
  end;
  if Length(Text) > 96 then
    Exit(Store(Text));
  Hash := HashString64(Text);
  if Hash = 0 then
    Hash := 1;
  Mask := Length(FSlots) - 1;
  Place := Hash and Mask;
  while FSlots[Place].Hash <> 0 do
  begin
    if (FSlots[Place].Hash = Hash) and (FSlots[Place].Text.Length = LongWord(Length(Text))) and
       (CompareByte(Buffer.Bytes[FSlots[Place].Text.Offset], Text[1], Length(Text)) = 0) then
      Exit(FSlots[Place].Text);
    Place := (Place + 1) and Mask;
  end;
  Result := Store(Text);
  FSlots[Place].Hash := Hash;
  FSlots[Place].Text := Result;
  Inc(FUsed);
  if FUsed * 2 > Length(FSlots) then
    Grow;
end;

function TStringPool.Get(constref Ref: TImageString): string;
begin
  SetLength(Result, Ref.Length);
  if Ref.Length > 0 then
    Move(Buffer.Bytes[Ref.Offset], Result[1], Ref.Length);
end;

end.
