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
  Checks of the JBIG2 decoder (Pdf.Jbig2) against the files in jbig2/:
  the datastream example of ITU-T T.88 Annex H (three pages: Huffman and
  MMR coding, arithmetic coding, refinement and aggregation, halftones),
  and streams made by make-jbig2-samples.py (generic templates and AT
  pixels, MMR, striped pages, refinements, arithmetic and Huffman text
  regions with standard and custom tables, aggregate symbols, retained
  statistics, halftones, the random-access file organisation), whose
  pages expected.txt gives as a hash (checked against jbig2dec where it
  decodes them). Also the arithmetic decoder test sequence of Annex H.2,
  hostile headers, and a few hundred deterministic mutations of every
  file, which only have to come back without a fault.
}
unit PdfTest.Jbig2;

{$mode objfpc}
{$H+}

interface

{ DataFolder is the tools/PdfTest folder. }
procedure RunJbig2Checks(const DataFolder: string);

implementation

uses
  SysUtils, Classes, TestChecks, Pdf.ArithmeticDecoder, Pdf.Jbig2, Pdf.Jbig2.Bitmaps, Pdf.Jbig2.Document;

const
  MutationsPerFile = 250;
  AnnexHPageHashes: array[1..3] of LongWord = ($7C9006B6, $7C9006B6, $A68981A3);
  AnnexHPageWidths: array[1..3] of LongInt = (64, 64, 37);
  AnnexHPageHeights: array[1..3] of LongInt = (56, 56, 8);

function LoadFile(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[0], Stream.Size);
  finally
    Stream.Free;
  end;
end;

function Fnv1a(const Bytes: TBytes): LongWord;
var
  Index: SizeInt;
begin
  Result := $811C9DC5;
  for Index := 0 to High(Bytes) do
    Result := LongWord((QWord(Result xor Bytes[Index]) * $01000193) and $FFFFFFFF);
end;

{ The test sequence of T.88 H.2: 30 coded bytes, decoded in one context,
  give 32 known bytes. }
procedure CheckArithmeticTestSequence;
const
  Coded: array[0..29] of Byte = ($84, $C7, $3B, $FC, $E1, $A1, $43, $04, $02, $20, $00, $00, $41, $0D, $BB, $86,
    $F4, $31, $7F, $FF, $88, $FF, $37, $47, $1A, $DB, $6A, $DF, $FF, $AC);
  Decoded: array[0..31] of Byte = ($00, $02, $00, $51, $00, $00, $00, $C0, $03, $52, $87, $2A, $AA, $AA, $AA, $AA,
    $82, $C0, $20, $00, $FC, $D7, $9E, $F6, $BF, $7F, $ED, $90, $4F, $46, $A3, $BF);
var
  Decoder: TArithmeticDecoder;
  Context: Byte;
  Index, Bit, Value: LongInt;
  Same: Boolean;
begin
  Context := 0;
  StartArithmeticDecoder(Decoder, @Coded[0], 0, Length(Coded));
  Same := True;
  for Index := 0 to High(Decoded) do
  begin
    Value := 0;
    for Bit := 0 to 7 do
      Value := (Value shl 1) or DecodeArithmeticBit(Decoder, Context);
    if Value <> Decoded[Index] then
      Same := False;
  end;
  Check(Same, 'jbig2: arithmetic decoder test sequence (T.88 H.2)');
end;

procedure CheckAnnexH(const Folder: string);
var
  Data, Bits: TBytes;
  Width, Height: LongInt;
  Page: LongInt;
  Document: TJbig2Document;
begin
  Data := LoadFile(Folder + 'annex-h.jb2');
  Check(DecodeJbig2(Data, nil, Width, Height, Bits) and (Width = 64) and (Height = 56) and
    (Fnv1a(Bits) = AnnexHPageHashes[1]), 'jbig2: Annex H first page through DecodeJbig2');
  for Page := 1 to 3 do
  begin
    ResetPixelBudget;
    Document := TJbig2Document.Create;
    try
      Document.PageNumber := Page;
      Document.Decode(Data);
      Check(Document.HasPage and (Document.FailedSegments = 0) and (Document.Page.Width = AnnexHPageWidths[Page]) and
        (Document.Page.Height = AnnexHPageHeights[Page]) and (Fnv1a(Document.Page.Bits) = AnnexHPageHashes[Page]),
        'jbig2: Annex H page ' + IntToStr(Page));
    finally
      Document.Free;
    end;
  end;
end;

procedure CheckSamples(const Folder: string; Files: TStrings);
var
  Lines, Fields: TStringList;
  Index: LongInt;
  Data, Globals, Bits: TBytes;
  Width, Height: LongInt;
  Decoded: Boolean;
begin
  Lines := TStringList.Create;
  Fields := TStringList.Create;
  try
    Lines.LoadFromFile(Folder + 'expected.txt');
    Fields.Delimiter := ' ';
    Fields.StrictDelimiter := True;
    for Index := 0 to Lines.Count - 1 do
    begin
      if (Lines[Index] = '') or (Lines[Index][1] = '#') then
        Continue;
      Fields.DelimitedText := Lines[Index];
      if Fields.Count < 5 then
        Continue;
      Data := LoadFile(Folder + Fields[0]);
      Globals := nil;
      if Fields[1] <> '-' then
        Globals := LoadFile(Folder + Fields[1]);
      Files.Add(Fields[0] + ' ' + Fields[1]);
      Decoded := DecodeJbig2(Data, Globals, Width, Height, Bits);
      Check(Decoded and (Width = StrToInt(Fields[2])) and (Height = StrToInt(Fields[3])) and
        (LowerCase(IntToHex(Fnv1a(Bits), 8)) = LowerCase(Fields[4])), 'jbig2: ' + Fields[0]);
    end;
  finally
    Fields.Free;
    Lines.Free;
  end;
end;

type
  THostileCase = record
    Name: string;
    Hex: string;
  end;

const
  { Segment headers and data that claim too much or too little. }
  HostileCases: array[0..8] of THostileCase = (
    (Name: 'huge page';
     Hex: '00000000300001000000130000FFFF001000000000000000000000400000'),
    (Name: 'region too large for a page of unknown height';
     Hex: '0000000030000100000013000003E8FFFFFFFF00000000000000004080000000000126000100000022000003E8000F4240' +
       '0000000000000000000003FFFDFF02FEFEFE0000000000000000'),
    (Name: 'many referred-to segments';
     Hex: '0000000100FFFFFFFF00000000000000000000000000000000'),
    (Name: 'symbol dictionary of 2^32 symbols';
     Hex: '000000000000010000001A00000000000000000000FFFFFFFFFFFFFFFF0000000000000000'),
    (Name: 'text region without symbols';
     Hex: '000000003000010000001300000040000000400000000000000000400000000000010600010000001F0000004000000040' +
       '0000000000000000000010FFFFFFFF0000000000000000'),
    (Name: 'truncated header';
     Hex: '000000003001'),
    (Name: 'unknown length of a non-generic segment';
     Hex: '00000000000000FFFFFFFF00000000'),
    (Name: 'Huffman table of 2^32 lines';
     Hex: '000000003500000000004900800000007FFFFFFF000000000000000000000000000000000000000000000000000000000000' +
       '00000000000000000000000000000000000000000000000000000000000000000000'),
    (Name: 'empty'; Hex: ''));

procedure CheckHostile;
var
  Index, FaultsBefore: LongInt;
  Data, Bits: TBytes;
  Width, Height: LongInt;
begin
  for Index := 0 to High(HostileCases) do
  begin
    FaultsBefore := InternalFaults;
    Data := TBytes(HexToBytes(HostileCases[Index].Hex));
    DecodeJbig2(Data, nil, Width, Height, Bits);
    Check((InternalFaults = FaultsBefore) and (Length(Bits) = Int64((Width + 7) div 8) * Height),
      'jbig2: hostile: ' + HostileCases[Index].Name);
  end;
end;

{ A copy of Data with a few bytes changed or cut short, chosen by Seed. }
function Mutated(const Data: TBytes; Seed: LongWord): TBytes;
var
  State: LongWord;
  Count, Index, Place: LongInt;

  function Next: LongWord;
  begin
    State := LongWord((QWord(State) * 1664525 + 1013904223) and $FFFFFFFF);
    Result := State shr 8;
  end;

begin
  State := LongWord((QWord(Seed) * 2654435761 + 12345) and $FFFFFFFF);
  Result := Copy(Data);
  if Length(Result) = 0 then
    Exit;
  case Next mod 4 of
    0:
      SetLength(Result, Next mod LongWord(Length(Result)));
    1:
      begin
        Count := 1 + Next mod 4;
        for Index := 1 to Count do
        begin
          Place := Next mod LongWord(Length(Result));
          Result[Place] := Result[Place] xor (1 shl (Next mod 8));
        end;
      end;
  else
    begin
      Count := 1 + Next mod 3;
      for Index := 1 to Count do
      begin
        Place := Next mod LongWord(Length(Result));
        Result[Place] := Byte(Next);
      end;
    end;
  end;
end;

procedure FuzzFile(const Folder, Name, GlobalsName: string);
var
  Data, Globals, Variant, Bits: TBytes;
  Seed: LongWord;
  Width, Height: LongInt;
  FaultsBefore: LongInt;
  Sound: Boolean;
begin
  Data := LoadFile(Folder + Name);
  Globals := nil;
  if GlobalsName <> '-' then
    Globals := LoadFile(Folder + GlobalsName);
  FaultsBefore := InternalFaults;
  Sound := True;
  for Seed := 1 to MutationsPerFile do
  begin
    Variant := Mutated(Data, Seed + LongWord(Length(Name)) * 7919);
    if DecodeJbig2(Variant, Globals, Width, Height, Bits) then
      if Length(Bits) <> Int64((Width + 7) div 8) * Height then
        Sound := False;
    if (Globals <> nil) and (Seed mod 4 = 0) then
      DecodeJbig2(Data, Mutated(Globals, Seed), Width, Height, Bits);
  end;
  Check(Sound and (InternalFaults = FaultsBefore), 'jbig2: ' + IntToStr(MutationsPerFile) + ' mutations of ' + Name);
end;

procedure RunJbig2Checks(const DataFolder: string);
var
  Folder: string;
  Files: TStringList;
  Index, Split: LongInt;
begin
  Folder := IncludeTrailingPathDelimiter(DataFolder) + 'jbig2' + PathDelim;
  CheckArithmeticTestSequence;
  CheckAnnexH(Folder);
  Files := TStringList.Create;
  try
    CheckSamples(Folder, Files);
    CheckHostile;
    FuzzFile(Folder, 'annex-h.jb2', '-');
    for Index := 0 to Files.Count - 1 do
    begin
      Split := Pos(' ', Files[Index]);
      FuzzFile(Folder, Copy(Files[Index], 1, Split - 1), Copy(Files[Index], Split + 1, MaxInt));
    end;
  finally
    Files.Free;
  end;
end;

end.
