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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Growing byte buffers for the stream filters' output, with a ceiling:
  a decoded stream may not pass MaximumDecodedSize (a few kilobytes of
  Flate data can claim gigabytes). Bytes past the ceiling are dropped
  and Overflowed says so.
}
unit Pdf.ByteBuffers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  MaximumDecodedSize = 512 * 1024 * 1024;

type
  TByteBuffer = record
    Bytes: TBytes;
    Count: SizeInt;
    Limit: SizeInt;
    Overflowed: Boolean;
  end;

procedure StartBuffer(out Buffer: TByteBuffer; Expected: SizeInt = 0; Limit: SizeInt = MaximumDecodedSize);
procedure AppendByte(var Buffer: TByteBuffer; Value: Byte); inline;
procedure AppendBytes(var Buffer: TByteBuffer; Source: PByte; Count: SizeInt);
{ Room for Count more bytes at Bytes[Count]; returns how many fit. }
function Reserve(var Buffer: TByteBuffer; Count: SizeInt): SizeInt;
function FinishBuffer(var Buffer: TByteBuffer): TBytes;

implementation

procedure StartBuffer(out Buffer: TByteBuffer; Expected: SizeInt; Limit: SizeInt);
begin
  Buffer.Bytes := nil;
  Buffer.Count := 0;
  Buffer.Limit := Limit;
  Buffer.Overflowed := False;
  if Expected > Limit then
    Expected := Limit;
  if Expected > 0 then
    SetLength(Buffer.Bytes, Expected);
end;

function Reserve(var Buffer: TByteBuffer; Count: SizeInt): SizeInt;
var
  NewSize: SizeInt;
begin
  if Count > Buffer.Limit - Buffer.Count then
  begin
    Count := Buffer.Limit - Buffer.Count;
    Buffer.Overflowed := True;
  end;
  if Count <= 0 then
    Exit(0);
  if Buffer.Count + Count > Length(Buffer.Bytes) then
  begin
    NewSize := Length(Buffer.Bytes) * 2;
    if NewSize < 256 then
      NewSize := 256;
    if NewSize < Buffer.Count + Count then
      NewSize := Buffer.Count + Count;
    if NewSize > Buffer.Limit then
      NewSize := Buffer.Limit;
    SetLength(Buffer.Bytes, NewSize);
  end;
  Result := Count;
end;

procedure AppendByte(var Buffer: TByteBuffer; Value: Byte);
begin
  if (Buffer.Count < Length(Buffer.Bytes)) or (Reserve(Buffer, 1) = 1) then
  begin
    Buffer.Bytes[Buffer.Count] := Value;
    Inc(Buffer.Count);
  end;
end;

procedure AppendBytes(var Buffer: TByteBuffer; Source: PByte; Count: SizeInt);
begin
  Count := Reserve(Buffer, Count);
  if Count > 0 then
  begin
    Move(Source^, Buffer.Bytes[Buffer.Count], Count);
    Inc(Buffer.Count, Count);
  end;
end;

function FinishBuffer(var Buffer: TByteBuffer): TBytes;
begin
  SetLength(Buffer.Bytes, Buffer.Count);
  Result := Buffer.Bytes;
  Buffer.Bytes := nil;
end;

end.
