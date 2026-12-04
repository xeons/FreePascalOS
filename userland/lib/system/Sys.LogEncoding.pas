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
  The bytes of the log's binary forms (Sys.LogRecords, Sys.LogProtocol,
  liblogging's journals): numbers little endian at fixed sizes,
  variable-length numbers (7 bits a byte, the low ones first, the top
  bit set while more follow), and texts as their length in that form
  followed by their bytes.

  A writer grows its buffer as it goes; a reader never reads past the
  bytes it was given, and once something does not fit it says Failed
  and gives zeros and empty texts from then on.
}
unit Sys.LogEncoding;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TLogByteWriter = record
    Bytes: TBytes;
    Count: LongInt;
  end;

  TLogByteReader = record
    Data: PByte;
    Count: LongWord;
    Position: LongWord;
    Failed: Boolean;
  end;

procedure StartWriter(out Writer: TLogByteWriter; Capacity: LongInt = 256);
{ The bytes written, the buffer cut to them. }
function WrittenBytes(var Writer: TLogByteWriter): TBytes;
procedure PutByte(var Writer: TLogByteWriter; Value: Byte);
procedure PutLongWord(var Writer: TLogByteWriter; Value: LongWord);
procedure PutQWord(var Writer: TLogByteWriter; Value: QWord);
procedure PutNumber(var Writer: TLogByteWriter; Value: QWord);
{ Text cut to Limit bytes (not inside a UTF-8 character). }
procedure PutText(var Writer: TLogByteWriter; const Text: string; Limit: LongInt);
procedure PutBytes(var Writer: TLogByteWriter; Data: Pointer; Count: LongInt);

procedure StartReader(out Reader: TLogByteReader; Data: PByte; Count: LongWord);
function TakeByte(var Reader: TLogByteReader): Byte;
function TakeLongWord(var Reader: TLogByteReader): LongWord;
function TakeQWord(var Reader: TLogByteReader): QWord;
function TakeNumber(var Reader: TLogByteReader): QWord;
{ A text of at most Limit bytes (a longer one fails the reader). }
function TakeText(var Reader: TLogByteReader; Limit: LongInt): string;
{ Bytes left unread. }
function RemainingBytes(const Reader: TLogByteReader): LongWord;

{ Text cut to at most Limit bytes without splitting a UTF-8 character. }
function CutUtf8(const Text: string; Limit: LongInt): string;

implementation

function CutUtf8(const Text: string; Limit: LongInt): string;
var
  Count: LongInt;
begin
  if Length(Text) <= Limit then
    Exit(Text);
  Count := Limit;
  { Back over continuation bytes (10xxxxxx) to a character's start. }
  while (Count > 0) and ((Ord(Text[Count + 1]) and $C0) = $80) do
    Dec(Count);
  Result := Copy(Text, 1, Count);
end;

{ --- Writing ------------------------------------------------------------------- }

procedure StartWriter(out Writer: TLogByteWriter; Capacity: LongInt);
begin
  Writer.Bytes := nil;
  SetLength(Writer.Bytes, Capacity);
  Writer.Count := 0;
end;

function WrittenBytes(var Writer: TLogByteWriter): TBytes;
begin
  SetLength(Writer.Bytes, Writer.Count);
  Result := Writer.Bytes;
end;

procedure Reserve(var Writer: TLogByteWriter; Extra: LongInt);
var
  Capacity: LongInt;
begin
  if Writer.Count + Extra <= Length(Writer.Bytes) then
    Exit;
  Capacity := Length(Writer.Bytes) * 2;
  if Capacity < Writer.Count + Extra then
    Capacity := Writer.Count + Extra + 64;
  SetLength(Writer.Bytes, Capacity);
end;

procedure PutByte(var Writer: TLogByteWriter; Value: Byte);
begin
  Reserve(Writer, 1);
  Writer.Bytes[Writer.Count] := Value;
  Inc(Writer.Count);
end;

procedure PutLongWord(var Writer: TLogByteWriter; Value: LongWord);
var
  Index: LongInt;
begin
  Reserve(Writer, 4);
  for Index := 0 to 3 do
    Writer.Bytes[Writer.Count + Index] := Byte(Value shr (8 * Index));
  Inc(Writer.Count, 4);
end;

procedure PutQWord(var Writer: TLogByteWriter; Value: QWord);
var
  Index: LongInt;
begin
  Reserve(Writer, 8);
  for Index := 0 to 7 do
    Writer.Bytes[Writer.Count + Index] := Byte(Value shr (8 * Index));
  Inc(Writer.Count, 8);
end;

procedure PutNumber(var Writer: TLogByteWriter; Value: QWord);
begin
  repeat
    if Value >= $80 then
      PutByte(Writer, Byte(Value and $7F) or $80)
    else
      PutByte(Writer, Byte(Value));
    Value := Value shr 7;
  until Value = 0;
end;

procedure PutBytes(var Writer: TLogByteWriter; Data: Pointer; Count: LongInt);
begin
  if Count <= 0 then
    Exit;
  Reserve(Writer, Count);
  Move(Data^, Writer.Bytes[Writer.Count], Count);
  Inc(Writer.Count, Count);
end;

procedure PutText(var Writer: TLogByteWriter; const Text: string; Limit: LongInt);
var
  Cut: string;
begin
  Cut := CutUtf8(Text, Limit);
  PutNumber(Writer, Length(Cut));
  if Length(Cut) > 0 then
    PutBytes(Writer, @Cut[1], Length(Cut));
end;

{ --- Reading ------------------------------------------------------------------- }

procedure StartReader(out Reader: TLogByteReader; Data: PByte; Count: LongWord);
begin
  Reader.Data := Data;
  Reader.Count := Count;
  Reader.Position := 0;
  Reader.Failed := Data = nil;
end;

function RemainingBytes(const Reader: TLogByteReader): LongWord;
begin
  if Reader.Failed or (Reader.Position >= Reader.Count) then
    Exit(0);
  Result := Reader.Count - Reader.Position;
end;

function TakeByte(var Reader: TLogByteReader): Byte;
begin
  if Reader.Failed or (Reader.Position + 1 > Reader.Count) then
  begin
    Reader.Failed := True;
    Exit(0);
  end;
  Result := Reader.Data[Reader.Position];
  Inc(Reader.Position);
end;

function TakeLongWord(var Reader: TLogByteReader): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  if Reader.Failed or (Reader.Position + 4 > Reader.Count) then
  begin
    Reader.Failed := True;
    Exit;
  end;
  for Index := 0 to 3 do
    Result := Result or (LongWord(Reader.Data[Reader.Position + LongWord(Index)]) shl (8 * Index));
  Inc(Reader.Position, 4);
end;

function TakeQWord(var Reader: TLogByteReader): QWord;
var
  Index: LongInt;
begin
  Result := 0;
  if Reader.Failed or (Reader.Position + 8 > Reader.Count) then
  begin
    Reader.Failed := True;
    Exit;
  end;
  for Index := 0 to 7 do
    Result := Result or (QWord(Reader.Data[Reader.Position + LongWord(Index)]) shl (8 * Index));
  Inc(Reader.Position, 8);
end;

function TakeNumber(var Reader: TLogByteReader): QWord;
var
  Shift: LongInt;
  Value: Byte;
begin
  Result := 0;
  Shift := 0;
  repeat
    Value := TakeByte(Reader);
    if Reader.Failed or (Shift > 56) then
    begin
      Reader.Failed := True;
      Exit(0);
    end;
    Result := Result or (QWord(Value and $7F) shl Shift);
    Inc(Shift, 7);
  until (Value and $80) = 0;
end;

function TakeText(var Reader: TLogByteReader; Limit: LongInt): string;
var
  TextLength: QWord;
begin
  Result := '';
  TextLength := TakeNumber(Reader);
  if Reader.Failed then
    Exit;
  if (TextLength > QWord(Limit)) or (QWord(Reader.Position) + TextLength > Reader.Count) then
  begin
    Reader.Failed := True;
    Exit;
  end;
  SetLength(Result, TextLength);
  if TextLength > 0 then
    Move(Reader.Data[Reader.Position], Result[1], TextLength);
  Inc(Reader.Position, LongWord(TextLength));
end;

end.
