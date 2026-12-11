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
  Checks of the JPEG 2000 decoder (Pdf.Jpx) against the files in jpx/:
  codestreams and JP2 files made with OpenJPEG's encoder, covering the
  progression orders, tiles, precincts, code-block styles, layers,
  irreversible coding, regions of interest, subsampling, signed and
  16-bit samples, PPM/PPT packet headers, palettes and channel
  definitions. expected.txt gives each file's size, components, colour
  space and either a hash of the exact samples (lossless) or a file of
  OpenJPEG's samples to match within a tolerance. Then hand-made hostile
  headers, and a few hundred deterministic mutations of every file
  (flipped and overwritten bytes, truncations), which only have to come
  back without a crash.
}
unit PdfTest.Jpx;

{$mode objfpc}
{$H+}

interface

{ DataFolder is the tools/PdfTest folder. }
procedure RunJpxChecks(const DataFolder: string);

implementation

uses
  SysUtils, Classes, TestChecks, Pdf.Jpx;

const
  MutationsPerFile = 300;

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

function SampleHash(const Samples: TBytes): LongWord;
var
  Index: SizeInt;
begin
  Result := 2166136261;
  for Index := 0 to High(Samples) do
    Result := LongWord((QWord(Result xor Samples[Index]) * 16777619) and $FFFFFFFF);
end;

function SplitWords(const Line: string): TStringArray;
begin
  Result := Line.Split([' '], TStringSplitOptions.ExcludeEmpty);
end;

procedure CheckExpectedFile(const Folder: string; const Words: TStringArray);
var
  Data, Expected: TBytes;
  Image: TJpxImage;
  Name: string;
  Width, Height, Components, ColourSpace, Tolerance, Difference, Largest: LongInt;
  HasAlpha: Boolean;
  Index: SizeInt;
begin
  Name := Words[0];
  Width := StrToInt(Words[1]);
  Height := StrToInt(Words[2]);
  Components := StrToInt(Words[3]);
  ColourSpace := StrToInt(Words[4]);
  HasAlpha := Words[5] = '1';
  Tolerance := StrToInt(Words[6]);
  Data := LoadFile(Folder + Name);
  Check(DecodeJpx(Data, Image), 'jpx ' + Name + ' decodes');
  Check((Image.Width = Width) and (Image.Height = Height) and (Image.ComponentCount = Components),
    'jpx ' + Name + ' size and components');
  Check(Ord(Image.ColorSpace) = ColourSpace, 'jpx ' + Name + ' colour space');
  Check(Image.HasAlpha = HasAlpha, 'jpx ' + Name + ' opacity');
  if Length(Image.Samples) <> Int64(Width) * Height * Components then
  begin
    Check(False, 'jpx ' + Name + ' sample count');
    Exit;
  end;
  if Tolerance = 0 then
    Check(LowerCase(IntToHex(SampleHash(Image.Samples), 8)) = LowerCase(Words[7]), 'jpx ' + Name + ' samples exact')
  else
  begin
    Expected := LoadFile(Folder + Words[7]);
    Largest := 0;
    if Length(Expected) = Length(Image.Samples) then
      for Index := 0 to High(Expected) do
      begin
        Difference := Abs(LongInt(Expected[Index]) - Image.Samples[Index]);
        if Difference > Largest then
          Largest := Difference;
      end
    else
      Largest := 256;
    Check(Largest <= Tolerance, 'jpx ' + Name + ' samples within ' + IntToStr(Tolerance));
  end;
end;

{ A bare codestream holding just SOC and a SIZ, then the given tail. }
function MakeMainHeader(Width, Height, TileWidth, TileHeight, Components: LongWord; const Tail: array of Byte): TBytes;
var
  Bytes: TBytes;
  Count: SizeInt;

  procedure Put(Value: LongWord; Size: LongInt);
  begin
    while Size > 0 do
    begin
      Dec(Size);
      Bytes[Count] := Byte(Value shr (8 * Size));
      Inc(Count);
    end;
  end;

var
  Index: LongInt;
begin
  Bytes := nil;
  SetLength(Bytes, 4 + 40 + 3 * Components + Length(Tail));
  Count := 0;
  Put($FF4F, 2);
  Put($FF51, 2);
  Put(38 + 3 * Components, 2);
  Put(0, 2);
  Put(Width, 4);
  Put(Height, 4);
  Put(0, 4);
  Put(0, 4);
  Put(TileWidth, 4);
  Put(TileHeight, 4);
  Put(0, 4);
  Put(0, 4);
  Put(Components, 2);
  for Index := 1 to Components do
  begin
    Put(7, 1);
    Put(1, 1);
    Put(1, 1);
  end;
  for Index := 0 to High(Tail) do
    Put(Tail[Index], 1);
  SetLength(Bytes, Count);
  Result := Bytes;
end;

procedure CheckHostileHeaders(const Folder: string);
const
  { COD (5/3, 5 levels, 64x64), QCD (no quantization), then one tile-part
    with a few bytes of packet data. }
  Parameters: array[0..52] of Byte = (
    $FF, $52, $00, $0C, $00, $00, $00, $01, $00, $05, $04, $04, $00, $01,
    $FF, $5C, $00, $13, $40, $48, $50, $50, $58, $50, $50, $58, $50, $50, $58, $50, $50, $58, $50, $50, $58,
    $FF, $90, $00, $0A, $00, $00, $00, $00, $00, $14, $00, $01, $FF, $93, $80, $00, $FF, $D9);
var
  Image: TJpxImage;
  Data: TBytes;
begin
  Check(not DecodeJpx(nil, Image), 'jpx empty data refused');
  Data := TBytes.Create(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14);
  Check(not DecodeJpx(Data, Image), 'jpx garbage refused');
  Data := MakeMainHeader(65536, 16, 65536, 16, 1, Parameters);
  Check(not DecodeJpx(Data, Image), 'jpx width over 65535 refused');
  Data := MakeMainHeader(20000, 20000, 20000, 20000, 1, Parameters);
  Check(not DecodeJpx(Data, Image), 'jpx over 2^28 samples refused');
  Data := MakeMainHeader(60000, 4000, 1, 1, 1, Parameters);
  Check(not DecodeJpx(Data, Image), 'jpx over 65535 tiles refused');
  Data := MakeMainHeader(64, 64, 64, 64, 1, Parameters);
  Check(DecodeJpx(Data, Image) and (Image.Width = 64) and (Length(Image.Samples) = 64 * 64),
    'jpx nearly empty tile still gives an image');
  SetLength(Data, 30);
  Check(not DecodeJpx(Data, Image), 'jpx truncated main header refused');
  Data := LoadFile(Folder + 'rgb-lossless.j2k');
  SetLength(Data, Length(Data) div 2);
  Check(DecodeJpx(Data, Image) and (Image.Width = 45) and (Image.ComponentCount = 3),
    'jpx truncated codestream keeps what was decoded');
end;

procedure FuzzFile(const Folder, Name: string);
var
  Original, Data: TBytes;
  Image: TJpxImage;
  State: LongWord;
  Mutation, Step, Position, Kind: LongInt;
  Survived: Boolean;

  function NextRandom: LongWord;
  begin
    State := State xor (State shl 13);
    State := State xor (State shr 17);
    State := State xor (State shl 5);
    Result := State;
  end;

begin
  Original := LoadFile(Folder + Name);
  State := 2463534242 xor LongWord(Length(Original));
  Survived := True;
  for Mutation := 1 to MutationsPerFile do
  begin
    Data := Copy(Original);
    Kind := NextRandom mod 4;
    case Kind of
      0: SetLength(Data, NextRandom mod LongWord(Length(Data)));
      1:
        for Step := 0 to NextRandom mod 8 do
        begin
          Position := NextRandom mod LongWord(Length(Data));
          Data[Position] := Data[Position] xor Byte(1 shl (NextRandom mod 8));
        end;
      2:
        for Step := 0 to NextRandom mod 4 do
          Data[NextRandom mod LongWord(Length(Data))] := Byte(NextRandom);
    else
      { The headers, where sizes and counts live. }
      for Step := 0 to NextRandom mod 6 do
      begin
        Position := NextRandom mod LongWord(Length(Data));
        if Position > 160 then
          Position := Position mod 160;
        Data[Position] := Byte(NextRandom);
      end;
    end;
    try
      DecodeJpx(Data, Image);
    except
      Survived := False;
    end;
  end;
  Check(Survived, 'jpx ' + Name + ' survives ' + IntToStr(MutationsPerFile) + ' mutations');
end;

procedure RunJpxChecks(const DataFolder: string);
var
  Folder, Line: string;
  Lines: TStringList;
  Words: TStringArray;
  Index: LongInt;
begin
  Folder := IncludeTrailingPathDelimiter(DataFolder) + 'jpx' + PathDelim;
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Folder + 'expected.txt');
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[Index]);
      if (Line = '') or (Line[1] = '#') then
        Continue;
      Words := SplitWords(Line);
      if Length(Words) < 8 then
        Continue;
      CheckExpectedFile(Folder, Words);
    end;
    CheckHostileHeaders(Folder);
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[Index]);
      if (Line = '') or (Line[1] = '#') then
        Continue;
      Words := SplitWords(Line);
      if Length(Words) >= 8 then
        FuzzFile(Folder, Words[0]);
    end;
  finally
    Lines.Free;
  end;
end;

end.
