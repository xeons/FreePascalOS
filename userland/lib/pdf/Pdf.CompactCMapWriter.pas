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
  Writes compact CMaps (the format is described in Pdf.CompactCMaps):
  for tools/CMapCompile and the tests, not used when reading PDFs.

  The ranges must be in key order without overlaps, as a parsed CMap
  has them. Neighbouring ranges that continue each other (the next code
  maps to the next CID, the same notdef CID, or the incremented
  destination) are joined first, which folds runs of single mappings.
  The body is deflated when that makes it smaller.
}
unit Pdf.CompactCMapWriter;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.CompactCMaps;

{ The compact form of Contents, deflated when Compress and smaller. }
function EncodeCompactCMap(const Contents: TCompactCMap; Compress: Boolean): TBytes;
{ Joins neighbouring ranges that continue each other (done by
  EncodeCompactCMap; public for the tests). }
procedure JoinCompactRanges(var Contents: TCompactCMap);

implementation

uses
  Compression.Formats,
  Compression.Deflater;

type
  TCompactWriter = record
    Data: TBytes;
    Count: SizeInt;
  end;

procedure WriteByte(var Writer: TCompactWriter; Value: Byte);
begin
  if Writer.Count = Length(Writer.Data) then
    SetLength(Writer.Data, 2 * Writer.Count + 4096);
  Writer.Data[Writer.Count] := Value;
  Inc(Writer.Count);
end;

procedure WriteNumber(var Writer: TCompactWriter; Value: QWord);
begin
  while Value >= $80 do
  begin
    WriteByte(Writer, Byte(Value and $7F) or $80);
    Value := Value shr 7;
  end;
  WriteByte(Writer, Byte(Value));
end;

procedure WriteSignedNumber(var Writer: TCompactWriter; Value: Int64);
begin
  if Value >= 0 then
    WriteNumber(Writer, QWord(Value) shl 1)
  else
    WriteNumber(Writer, (QWord(-(Value + 1)) shl 1) or 1);
end;

procedure WriteText(var Writer: TCompactWriter; const Text: RawByteString);
var
  Index: LongInt;
begin
  WriteNumber(Writer, Length(Text));
  for Index := 1 to Length(Text) do
    WriteByte(Writer, Ord(Text[Index]));
end;

{ Joining }

procedure JoinCidRanges(var Ranges: TCompactCidRanges; Notdef: Boolean);
var
  Index: LongInt;
  Kept: LongInt;
  Continues: Boolean;
begin
  Kept := 0;
  for Index := 0 to High(Ranges) do
  begin
    Continues := False;
    if (Kept > 0) and (Ranges[Kept - 1].High + 1 = Ranges[Index].Low) and
       (Ranges[Kept - 1].High shr 32 = Ranges[Index].Low shr 32) then
    begin
      if Notdef then
        Continues := Ranges[Kept - 1].Cid = Ranges[Index].Cid
      else
        Continues := Int64(Ranges[Kept - 1].Cid) + Int64(Ranges[Kept - 1].High - Ranges[Kept - 1].Low) + 1 =
          Ranges[Index].Cid;
    end;
    if Continues then
      Ranges[Kept - 1].High := Ranges[Index].High
    else
    begin
      Ranges[Kept] := Ranges[Index];
      Inc(Kept);
    end;
  end;
  SetLength(Ranges, Kept);
end;

function UnicodeContinues(const Previous, Next: TCompactUnicodeRange): Boolean;
begin
  Result := not Previous.IsArray and not Next.IsArray and (Previous.High + 1 = Next.Low) and
    (Previous.High shr 32 = Next.Low shr 32) and (Next.High - Previous.Low < CompactMaximumSpan) and
    (Length(Previous.Texts[0]) = Length(Next.Texts[0])) and
    (IncrementedText(Previous.Texts[0], Next.Low - Previous.Low) = Next.Texts[0]);
end;

procedure JoinUnicodeRanges(var Ranges: array of TCompactUnicodeRange; out Kept: LongInt);
var
  Index: LongInt;
begin
  Kept := 0;
  for Index := 0 to High(Ranges) do
    if (Kept > 0) and UnicodeContinues(Ranges[Kept - 1], Ranges[Index]) then
      Ranges[Kept - 1].High := Ranges[Index].High
    else
    begin
      if Kept <> Index then
        Ranges[Kept] := Ranges[Index];
      Inc(Kept);
    end;
end;

procedure JoinCompactRanges(var Contents: TCompactCMap);
var
  Kept: LongInt;
begin
  JoinCidRanges(Contents.Cids, False);
  JoinCidRanges(Contents.Notdefs, True);
  JoinUnicodeRanges(Contents.Unicodes, Kept);
  SetLength(Contents.Unicodes, Kept);
end;

{ Writing }

procedure WriteCidRanges(var Writer: TCompactWriter; const Ranges: TCompactCidRanges; Notdef: Boolean);
var
  Index: LongInt;
  Expected: QWord;
  Predicted: Int64;
begin
  WriteNumber(Writer, Length(Ranges));
  Expected := 0;
  Predicted := 0;
  for Index := 0 to High(Ranges) do
  begin
    WriteNumber(Writer, Ranges[Index].Low - Expected);
    WriteNumber(Writer, Ranges[Index].High - Ranges[Index].Low);
    WriteSignedNumber(Writer, Int64(Ranges[Index].Cid) - Predicted);
    Expected := Ranges[Index].High + 1;
    if Notdef then
      Predicted := Ranges[Index].Cid
    else
      Predicted := Int64(Ranges[Index].Cid) + Int64(Ranges[Index].High - Ranges[Index].Low) + 1;
  end;
end;

procedure WriteUnicodeRanges(var Writer: TCompactWriter; const Ranges: array of TCompactUnicodeRange);
var
  Index: LongInt;
  TextIndex: LongInt;
  Expected: QWord;
  Predicted: array[0..4] of QWord;
  Text: RawByteString;
  Span: QWord;
begin
  WriteNumber(Writer, Length(Ranges));
  Expected := 0;
  FillChar(Predicted, SizeOf(Predicted), 0);
  for Index := 0 to High(Ranges) do
  begin
    Span := Ranges[Index].High - Ranges[Index].Low;
    WriteNumber(Writer, Ranges[Index].Low - Expected);
    WriteNumber(Writer, Span);
    Expected := Ranges[Index].High + 1;
    if Ranges[Index].IsArray then
    begin
      WriteByte(Writer, CompactUnicodeArray);
      for TextIndex := 0 to High(Ranges[Index].Texts) do
        WriteText(Writer, Ranges[Index].Texts[TextIndex]);
      Continue;
    end;
    WriteByte(Writer, CompactUnicodeIncrement);
    Text := Ranges[Index].Texts[0];
    if Length(Text) > 4 then
    begin
      WriteText(Writer, Text);
      Continue;
    end;
    WriteNumber(Writer, Length(Text));
    WriteSignedNumber(Writer, Int64(TextNumber(Text)) - Int64(Predicted[Length(Text)]));
    Predicted[Length(Text)] := TextNumber(Text) + Span + 1;
  end;
end;

function Deflated(const Body: TBytes; Count: SizeInt): TBytes;
var
  Deflater: TDeflater;
  Outcome: TDeflateResult;
  Written: SizeInt;
  Total: SizeInt;
begin
  Result := nil;
  SetLength(Result, Count + Count div 8 + 1024);
  Total := 0;
  Deflater := TDeflater.Create(FormatZlib, CompressionLevelBest);
  try
    Deflater.SetInput(@Body[0], Count);
    repeat
      if Total = Length(Result) then
        SetLength(Result, 2 * Length(Result));
      Written := 0;
      Outcome := Deflater.Compress(@Result[Total], Length(Result) - Total, Written, True);
      Inc(Total, Written);
    until Outcome = DeflateFinished;
  finally
    Deflater.Free;
  end;
  SetLength(Result, Total);
end;

function EncodeCompactCMap(const Contents: TCompactCMap; Compress: Boolean): TBytes;
var
  Joined: TCompactCMap;
  Writer: TCompactWriter;
  Index: LongInt;
  ByteIndex: LongInt;
  Compressed: TBytes;
  Flags: Byte;
  Body: TBytes;
begin
  Joined := Contents;
  Joined.Cids := Copy(Contents.Cids);
  Joined.Notdefs := Copy(Contents.Notdefs);
  Joined.Unicodes := Copy(Contents.Unicodes);
  JoinCompactRanges(Joined);
  Writer.Data := nil;
  Writer.Count := 0;
  if Joined.WritingMode in [0, 1] then
    WriteByte(Writer, Joined.WritingMode)
  else
    WriteByte(Writer, 255);
  WriteText(Writer, Joined.ParentName);
  WriteNumber(Writer, Length(Joined.Codespaces));
  for Index := 0 to High(Joined.Codespaces) do
  begin
    WriteByte(Writer, Joined.Codespaces[Index].ByteCount);
    for ByteIndex := 0 to Joined.Codespaces[Index].ByteCount - 1 do
      WriteByte(Writer, Joined.Codespaces[Index].Low[ByteIndex]);
    for ByteIndex := 0 to Joined.Codespaces[Index].ByteCount - 1 do
      WriteByte(Writer, Joined.Codespaces[Index].High[ByteIndex]);
  end;
  WriteCidRanges(Writer, Joined.Cids, False);
  WriteCidRanges(Writer, Joined.Notdefs, True);
  WriteUnicodeRanges(Writer, Joined.Unicodes);
  Flags := 0;
  Body := Copy(Writer.Data, 0, Writer.Count);
  if Compress then
  begin
    Compressed := Deflated(Writer.Data, Writer.Count);
    if Length(Compressed) < Writer.Count then
    begin
      Body := Compressed;
      Flags := CompactCMapDeflated;
    end;
  end;
  Result := nil;
  SetLength(Result, CompactCMapHeaderSize + Length(Body));
  for Index := 1 to Length(CompactCMapMagic) do
    Result[Index - 1] := Ord(CompactCMapMagic[Index]);
  Result[6] := CompactCMapVersion;
  Result[7] := Flags;
  if Length(Body) > 0 then
    Move(Body[0], Result[CompactCMapHeaderSize], Length(Body));
end;

end.
