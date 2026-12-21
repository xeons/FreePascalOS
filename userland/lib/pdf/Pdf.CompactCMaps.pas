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
  Compact CMaps: the binary form the predefined CMaps are installed in
  (/lib/pdf/cmaps, compiled from Adobe's text files by
  tools/CMapCompile), and the mappings of a CMap as plain records.

  A compact CMap holds what a parsed CMap holds after its ranges are
  sorted and cut apart, so loading one is reading it in order:

    header   'FPCMap', the version (1), flags (bit 0: the body is zlib
             data, inflated before reading)
    body     the writing mode (a byte: 0, 1, or 255 for none given)
             the name of the CMap it uses (usecmap): a length and the
               name, empty for none; it is loaded by name, as text ones
               are
             the codespace ranges: a count, then for each the byte
               count (1-4), the low bytes and the high bytes
             the CID ranges, the notdef ranges, the Unicode ranges

  Numbers are unsigned LEB128 varints; signed ones are zigzagged first.
  Each list of ranges is a count, then the ranges in key order (a key
  is a code with its byte count above its 32 bits, Pdf.CMapRanges):
  the gap from the end of the previous range (from key 0 for the first)
  and the span (High - Low), then

    CID ranges     the CID at Low, less the CID the previous range would
                   have given next (consecutive single mappings are
                   folded into one range when compiling)
    notdef ranges  the CID, less the previous range's
    Unicode ranges a kind byte: 0 for a destination string that is
                   incremented along the range (its length, then for 1
                   to 4 bytes the number it holds less the one the
                   previous range of that length would have given next,
                   longer ones as bytes), 1 for one string a code (each
                   a length and the bytes)

  The decoder checks everything it reads: keys must rise and keep their
  byte count, counts and values stay within Pdf.CMaps' limits; a file
  that breaks a rule is refused whole.
}
unit Pdf.CompactCMaps;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.CMapRanges;

const
  CompactCMapMagic = 'FPCMap';
  CompactCMapVersion = 1;
  CompactCMapHeaderSize = 8;
  CompactCMapDeflated = 1;
  CompactUnicodeIncrement = 0;
  CompactUnicodeArray = 1;
  { The limits Pdf.CMaps puts on text CMaps. }
  CompactMaximumEntries = 1000000;
  CompactMaximumSpan = 65536;
  CompactMaximumTextBytes = 1024;
  CompactMaximumBodySize = 64 * 1024 * 1024;

type
  { Codes Low to High (keys) to CIDs from Cid up; for notdef ranges,
    every code to Cid. }
  TCompactCidRange = record
    Low: QWord;
    High: QWord;
    Cid: LongInt;
  end;
  TCompactCidRanges = array of TCompactCidRange;

  { Codes Low to High to UTF-16BE text: Texts[0] incremented by the
    code's distance from Low, or (IsArray) Texts[code - Low]. }
  TCompactUnicodeRange = record
    Low: QWord;
    High: QWord;
    IsArray: Boolean;
    Texts: array of RawByteString;
  end;

  TCompactCMap = record
    { -1 when the CMap does not say. }
    WritingMode: LongInt;
    ParentName: string;
    Codespaces: array of TCodespaceRange;
    Cids: TCompactCidRanges;
    Notdefs: TCompactCidRanges;
    Unicodes: array of TCompactUnicodeRange;
  end;

procedure ClearCompactCMap(out Contents: TCompactCMap);
{ Whether Data starts like a compact CMap (any version). }
function IsCompactCMap(const Data: TBytes): Boolean;
{ Reads a compact CMap; False (and Contents empty) if it is not one, has
  another version, or breaks a rule. }
function DecodeCompactCMap(const Data: TBytes; out Contents: TCompactCMap): Boolean;
{ Destination incremented by Offset, as a big-endian number. }
function IncrementedText(const Destination: RawByteString; Offset: QWord): RawByteString;
{ The first bytes of Text (up to 4) as a big-endian number. }
function TextNumber(const Text: RawByteString): QWord;

implementation

uses
  Pdf.CompressionFilters;

type
  TCompactReader = record
    Data: TBytes;
    Position: SizeInt;
    Failed: Boolean;
  end;

procedure ClearCompactCMap(out Contents: TCompactCMap);
begin
  Contents.WritingMode := -1;
  Contents.ParentName := '';
  Contents.Codespaces := nil;
  Contents.Cids := nil;
  Contents.Notdefs := nil;
  Contents.Unicodes := nil;
end;

function IsCompactCMap(const Data: TBytes): Boolean;
var
  Index: LongInt;
begin
  Result := Length(Data) >= CompactCMapHeaderSize;
  if not Result then
    Exit;
  for Index := 1 to Length(CompactCMapMagic) do
    if Data[Index - 1] <> Ord(CompactCMapMagic[Index]) then
      Exit(False);
end;

function IncrementedText(const Destination: RawByteString; Offset: QWord): RawByteString;
var
  Index: LongInt;
  Carry: QWord;
begin
  Result := Destination;
  UniqueString(Result);
  Carry := Offset;
  Index := Length(Result);
  while (Carry <> 0) and (Index >= 1) do
  begin
    Carry := Carry + Ord(Result[Index]);
    Result[Index] := Chr(Carry and $FF);
    Carry := Carry shr 8;
    Dec(Index);
  end;
end;

function TextNumber(const Text: RawByteString): QWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 1 to Length(Text) do
    if Index <= 4 then
      Result := (Result shl 8) or Ord(Text[Index]);
end;

{ Reading }

function ReadByte(var Reader: TCompactReader): Byte;
begin
  if Reader.Position >= Length(Reader.Data) then
  begin
    Reader.Failed := True;
    Exit(0);
  end;
  Result := Reader.Data[Reader.Position];
  Inc(Reader.Position);
end;

function ReadNumber(var Reader: TCompactReader): QWord;
var
  Shift: LongInt;
  Value: Byte;
begin
  Result := 0;
  Shift := 0;
  repeat
    Value := ReadByte(Reader);
    if Reader.Failed or (Shift > 63) then
    begin
      Reader.Failed := True;
      Exit(0);
    end;
    Result := Result or (QWord(Value and $7F) shl Shift);
    Inc(Shift, 7);
  until (Value and $80) = 0;
end;

function ReadSignedNumber(var Reader: TCompactReader): Int64;
var
  Value: QWord;
begin
  Value := ReadNumber(Reader);
  if (Value and 1) = 0 then
    Result := Int64(Value shr 1)
  else
    Result := -Int64(Value shr 1) - 1;
end;

{ A count no larger than Limit (and no larger than the bytes left could
  hold, so that a broken count cannot ask for a huge array). }
function ReadCount(var Reader: TCompactReader; Limit: QWord): LongInt;
var
  Value: QWord;
begin
  Value := ReadNumber(Reader);
  if (Value > Limit) or (Value > QWord(Length(Reader.Data) - Reader.Position)) then
  begin
    Reader.Failed := True;
    Exit(0);
  end;
  Result := LongInt(Value);
end;

function ReadText(var Reader: TCompactReader; Count: LongInt): RawByteString;
begin
  Result := '';
  if (Count < 0) or (Count > Length(Reader.Data) - Reader.Position) then
  begin
    Reader.Failed := True;
    Exit;
  end;
  SetLength(Result, Count);
  if Count > 0 then
    Move(Reader.Data[Reader.Position], Result[1], Count);
  Inc(Reader.Position, Count);
end;

{ The next range's keys: Low from the gap after Expected (the key after
  the previous range), High from the span; both of one byte count. }
function ReadKeys(var Reader: TCompactReader; var Expected: QWord; out Low, High: QWord): Boolean;
var
  Gap: QWord;
  Span: QWord;
begin
  Gap := ReadNumber(Reader);
  Span := ReadNumber(Reader);
  Low := 0;
  High := 0;
  Result := False;
  if Reader.Failed or (Gap > QWord(5) shl 32) or (Span > $FFFFFFFF) then
    Exit;
  Low := Expected + Gap;
  High := Low + Span;
  if (Low shr 32 < 1) or (Low shr 32 > 4) or (High shr 32 <> Low shr 32) then
    Exit;
  Expected := High + 1;
  Result := True;
end;

procedure ReadCodespaces(var Reader: TCompactReader; var Contents: TCompactCMap);
var
  Count: LongInt;
  Index: LongInt;
  ByteIndex: LongInt;
  Range: TCodespaceRange;
begin
  Count := ReadCount(Reader, 1024);
  SetLength(Contents.Codespaces, Count);
  for Index := 0 to Count - 1 do
  begin
    FillChar(Range, SizeOf(Range), 0);
    Range.ByteCount := ReadByte(Reader);
    if (Range.ByteCount < 1) or (Range.ByteCount > 4) then
      Reader.Failed := True;
    if Reader.Failed then
      Exit;
    for ByteIndex := 0 to Range.ByteCount - 1 do
      Range.Low[ByteIndex] := ReadByte(Reader);
    for ByteIndex := 0 to Range.ByteCount - 1 do
      Range.High[ByteIndex] := ReadByte(Reader);
    Contents.Codespaces[Index] := Range;
  end;
end;

procedure ReadCidRanges(var Reader: TCompactReader; Notdef: Boolean; out Ranges: array of TCompactCidRange;
  Count: LongInt);
var
  Index: LongInt;
  Expected: QWord;
  Predicted: Int64;
  Cid: Int64;
begin
  Expected := 0;
  Predicted := 0;
  for Index := 0 to Count - 1 do
  begin
    if not ReadKeys(Reader, Expected, Ranges[Index].Low, Ranges[Index].High) then
    begin
      Reader.Failed := True;
      Exit;
    end;
    Cid := Predicted + ReadSignedNumber(Reader);
    if Reader.Failed or (Cid < 0) or (Cid > High(LongInt)) or
       (not Notdef and (Int64(Ranges[Index].High - Ranges[Index].Low) > High(LongInt) - Cid)) then
    begin
      Reader.Failed := True;
      Exit;
    end;
    Ranges[Index].Cid := Cid;
    if Notdef then
      Predicted := Cid
    else
      Predicted := Cid + Int64(Ranges[Index].High - Ranges[Index].Low) + 1;
  end;
end;

procedure ReadCidList(var Reader: TCompactReader; Notdef: Boolean; var Ranges: TCompactCidRanges);
var
  Count: LongInt;
begin
  Count := ReadCount(Reader, CompactMaximumEntries);
  SetLength(Ranges, Count);
  if not Reader.Failed and (Count > 0) then
    ReadCidRanges(Reader, Notdef, Ranges, Count);
end;

{ An incremented destination: Predicted holds, for each length 1 to 4,
  the number the previous range of that length would have given next. }
{$push}{$Q-}{$R-} { a negative increment adds modulo 2^64, then the text length masks it }
function ReadIncrementText(var Reader: TCompactReader; var Predicted: array of QWord; Span: QWord): RawByteString;
var
  TextLength: LongInt;
  Value: QWord;
  Index: LongInt;
begin
  Result := '';
  { Not ReadCount: the bytes of a short destination are not stored. }
  Value := ReadNumber(Reader);
  if Reader.Failed or (Value = 0) or (Value > CompactMaximumTextBytes) then
  begin
    Reader.Failed := True;
    Exit;
  end;
  TextLength := Value;
  if TextLength > 4 then
    Exit(ReadText(Reader, TextLength));
  Value := Predicted[TextLength] + QWord(ReadSignedNumber(Reader));
  if TextLength < 4 then
    Value := Value and ((QWord(1) shl (8 * TextLength)) - 1)
  else
    Value := Value and $FFFFFFFF;
  SetLength(Result, TextLength);
  for Index := TextLength downto 1 do
  begin
    Result[Index] := Chr(Value and $FF);
    Value := Value shr 8;
  end;
  Predicted[TextLength] := TextNumber(Result) + Span + 1;
end;
{$pop}

procedure ReadUnicodeList(var Reader: TCompactReader; var Contents: TCompactCMap);
var
  Count: LongInt;
  Index: LongInt;
  TextIndex: LongInt;
  Expected: QWord;
  Kind: Byte;
  Predicted: array[0..4] of QWord;
  Span: QWord;
begin
  Count := ReadCount(Reader, CompactMaximumEntries);
  SetLength(Contents.Unicodes, Count);
  Expected := 0;
  FillChar(Predicted, SizeOf(Predicted), 0);
  for Index := 0 to Count - 1 do
  begin
    if Reader.Failed then
      Exit;
    if not ReadKeys(Reader, Expected, Contents.Unicodes[Index].Low, Contents.Unicodes[Index].High) then
    begin
      Reader.Failed := True;
      Exit;
    end;
    Span := Contents.Unicodes[Index].High - Contents.Unicodes[Index].Low;
    Kind := ReadByte(Reader);
    if Span >= CompactMaximumSpan then
      Reader.Failed := True
    else if Kind = CompactUnicodeIncrement then
    begin
      Contents.Unicodes[Index].IsArray := False;
      SetLength(Contents.Unicodes[Index].Texts, 1);
      Contents.Unicodes[Index].Texts[0] := ReadIncrementText(Reader, Predicted, Span);
    end
    else if Kind = CompactUnicodeArray then
    begin
      Contents.Unicodes[Index].IsArray := True;
      SetLength(Contents.Unicodes[Index].Texts, Span + 1);
      for TextIndex := 0 to LongInt(Span) do
        Contents.Unicodes[Index].Texts[TextIndex] := ReadText(Reader, ReadCount(Reader, CompactMaximumTextBytes));
    end
    else
      Reader.Failed := True;
  end;
end;

function DecodeBody(const Body: TBytes; out Contents: TCompactCMap): Boolean;
var
  Reader: TCompactReader;
  WritingMode: Byte;
begin
  ClearCompactCMap(Contents);
  Reader.Data := Body;
  Reader.Position := 0;
  Reader.Failed := False;
  WritingMode := ReadByte(Reader);
  if WritingMode in [0, 1] then
    Contents.WritingMode := WritingMode
  else if WritingMode <> 255 then
    Reader.Failed := True;
  Contents.ParentName := ReadText(Reader, ReadCount(Reader, 127));
  if not Reader.Failed then
    ReadCodespaces(Reader, Contents);
  if not Reader.Failed then
    ReadCidList(Reader, False, Contents.Cids);
  if not Reader.Failed then
    ReadCidList(Reader, True, Contents.Notdefs);
  if not Reader.Failed then
    ReadUnicodeList(Reader, Contents);
  Result := not Reader.Failed and (Reader.Position = Length(Body));
  if not Result then
    ClearCompactCMap(Contents);
end;

function DecodeCompactCMap(const Data: TBytes; out Contents: TCompactCMap): Boolean;
var
  Body: TBytes;
  Flags: Byte;
begin
  ClearCompactCMap(Contents);
  Result := False;
  if not IsCompactCMap(Data) or (Data[6] <> CompactCMapVersion) then
    Exit;
  Flags := Data[7];
  if (Flags and not CompactCMapDeflated) <> 0 then
    Exit;
  if (Flags and CompactCMapDeflated) <> 0 then
    Body := DecodeFlate(@Data[CompactCMapHeaderSize], Length(Data) - CompactCMapHeaderSize)
  else
    Body := Copy(Data, CompactCMapHeaderSize, Length(Data) - CompactCMapHeaderSize);
  if (Length(Body) = 0) or (Length(Body) > CompactMaximumBodySize) then
    Exit;
  Result := DecodeBody(Body, Contents);
end;

end.
