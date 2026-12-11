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
  Bare CFF font programs, as PDF files embed them (FontFile3 with
  /Subtype /Type1C or /CIDFontType0C), written from Adobe Technical
  Note #5176.

  libfont reads the outlines (Font.CffOutlines: the Top DICT, the
  Private DICTs and subroutines, FDArray and FDSelect; the charstrings
  run in Font.CffCharStrings, with accented endchar glyphs found
  through StandardEncoding). Here is what a PDF needs besides: the
  first font of the font set, its glyph names (the charset gives each
  glyph a string ID, Pdf.CffStandardData names those below 391, the
  String INDEX the rest), its built-in encoding (Standard, Expert or
  its own, formats 0 and 1 with supplements), the FontMatrix and the
  advances from the charstrings' widths (nominalWidthX plus the width
  given, else defaultWidthX).

  A CID-keyed font (with a ROS) has no names or encoding: its charset
  gives each glyph a CID instead. Its FontMatrix is each font DICT's
  (FDArray) combined with the Top DICT's when both have one; a glyph
  whose font DICT has another matrix than font DICT 0 is moved into
  font DICT 0's units, which FontMatrix gives.
}
unit Pdf.CffFonts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Contnrs,
  Font.FontData,
  Font.CffData,
  Font.CffCharStrings,
  Font.CffOutlines,
  Font.Outlines,
  Pdf.FontPrograms;

type
  TCffFontProgram = class(TPdfFontProgram)
  private
    FData: TBytes;
    FTable: TFontTable;
    FLoaded: Boolean;
    FOutlines: TCffOutlines;
    FStrings: TCffIndex;
    FGlyphCount: LongInt;
    FCidKeyed: Boolean;
    { Each glyph's SID (CID in a CID-keyed font). }
    FGlyphSids: array of LongWord;
    { Glyph + 1 by name (the first glyph of a name). }
    FNames: TFPHashList;
    FCidGlyphs: array of LongInt;
    FCodeGlyphs: array[0..255] of LongInt;
    FCodeNames: array[0..255] of string;
    FStandardCodeGlyphs: array of LongInt;
    { For each font DICT, whether its glyphs need moving into font
      DICT 0's units, and the matrix that does it. }
    FFontDictMoves: array of Boolean;
    FFontDictMatrices: array of TFontMatrix;
    FAdvances: array of Double;
    FAdvanceKnown: array of Boolean;
    function Open: Boolean;
    function StringForSid(Sid: LongWord): string;
    procedure ReadCharset(const TopDict: TFontTable);
    procedure ReadNames;
    procedure ReadEncoding(const TopDict: TFontTable);
    procedure ReadFontMatrices(const TopDict: TFontTable);
  public
    constructor Create(const Data: TBytes);
    destructor Destroy; override;
    { The program in Data, or nil if it is broken. }
    class function Load(const Data: TBytes): TCffFontProgram;
    function GlyphCount: LongInt; override;
    function GlyphOutline(Glyph: LongInt; out Outline: TGlyphOutline): Boolean; override;
    function GlyphAdvance(Glyph: LongInt): Double; override;
    function GlyphForName(const Name: string): LongInt; override;
    function GlyphName(Glyph: LongInt): string; override;
    function GlyphForBuiltInCode(Code: LongInt): LongInt; override;
    function BuiltInCodeName(Code: LongInt): string; override;
    function GlyphForCid(Cid: LongInt): LongInt; override;
    function IsCidKeyed: Boolean; override;
    property Loaded: Boolean read FLoaded;
  end;

implementation

uses
  Pdf.CffStandardData;

const
  OperatorCharset = 15;
  OperatorEncoding = 16;
  OperatorCharStrings = 17;
  OperatorFontMatrix = EscapedOperator + 7;
  OperatorRegistryOrderingSupplement = EscapedOperator + 30;
  OperatorFontArray = EscapedOperator + 36;
  MaximumNameLength = 255;
  MaximumCid = 65535;
  MaximumFontDicts = 256;

{ A FontMatrix from DICT operands, if they make a usable one. }
function MatrixFromOperands(const Operands: TDictOperands; out Matrix: TFontMatrix): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if Operands.Count < 6 then
    Exit;
  for Index := 0 to 5 do
  begin
    if not (Abs(Operands.Values[Index]) < 1E6) then
      Exit;
    Matrix[Index] := Operands.Values[Index];
  end;
  Result := Abs(Matrix[0] * Matrix[3] - Matrix[1] * Matrix[2]) > 1E-15;
end;

{ First, then Second (PostScript's First Second matrix concat). }
function ConcatenateMatrices(const First, Second: TFontMatrix): TFontMatrix;
begin
  Result[0] := First[0] * Second[0] + First[1] * Second[2];
  Result[1] := First[0] * Second[1] + First[1] * Second[3];
  Result[2] := First[2] * Second[0] + First[3] * Second[2];
  Result[3] := First[2] * Second[1] + First[3] * Second[3];
  Result[4] := First[4] * Second[0] + First[5] * Second[2] + Second[4];
  Result[5] := First[4] * Second[1] + First[5] * Second[3] + Second[5];
end;

function InvertMatrix(const Matrix: TFontMatrix): TFontMatrix;
var
  Determinant: Double;
begin
  Determinant := Matrix[0] * Matrix[3] - Matrix[1] * Matrix[2];
  Result[0] := Matrix[3] / Determinant;
  Result[1] := -Matrix[1] / Determinant;
  Result[2] := -Matrix[2] / Determinant;
  Result[3] := Matrix[0] / Determinant;
  Result[4] := -(Matrix[4] * Result[0] + Matrix[5] * Result[2]);
  Result[5] := -(Matrix[4] * Result[1] + Matrix[5] * Result[3]);
end;

function SameMatrix(const First, Second: TFontMatrix): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to 5 do
    if Abs(First[Index] - Second[Index]) > 1E-12 * (1 + Abs(First[Index])) then
      Exit(False);
  Result := True;
end;

constructor TCffFontProgram.Create(const Data: TBytes);
begin
  inherited Create;
  FData := Data;
  FNames := TFPHashList.Create;
  FLoaded := Open;
end;

destructor TCffFontProgram.Destroy;
begin
  FNames.Free;
  inherited Destroy;
end;

class function TCffFontProgram.Load(const Data: TBytes): TCffFontProgram;
begin
  Result := TCffFontProgram.Create(Data);
  if not Result.Loaded then
    FreeAndNil(Result);
end;

function TCffFontProgram.Open: Boolean;
var
  HeaderSize: LongWord;
  Names: TCffIndex;
  TopDicts: TCffIndex;
  TopDict: TFontTable;
  CharStrings: TCffIndex;
  Operands: TDictOperands;
  Code: LongInt;
begin
  Result := False;
  for Code := 0 to 255 do
  begin
    FCodeGlyphs[Code] := -1;
    FCodeNames[Code] := '';
  end;
  FTable := FontTableAt(FData, 0, Length(FData));
  if not Has(FTable, 0, 4) or (ReadByte(FTable, 0) <> 1) then
    Exit;
  HeaderSize := ReadByte(FTable, 2);
  if not ReadCffIndex(FTable, HeaderSize, False, Names) or
     not ReadCffIndex(FTable, Names.EndOffset, False, TopDicts) or (TopDicts.Count < 1) or
     not ReadCffIndex(FTable, TopDicts.EndOffset, False, FStrings) then
    Exit;
  TopDict := CffIndexItem(TopDicts, 0);
  if not FindDictOperands(TopDict, OperatorCharStrings, Operands) or (Operands.Count < 1) or
     not (Operands.Values[0] > 0) or (Operands.Values[0] >= Length(FData)) or
     not ReadCffIndex(FTable, Trunc(Operands.Values[0]), False, CharStrings) or (CharStrings.Count = 0) then
    Exit;
  FGlyphCount := CharStrings.Count;
  if not OpenCffOutlines(FTable, False, FGlyphCount, FOutlines) then
    Exit;
  FCidKeyed := FindDictOperands(TopDict, OperatorRegistryOrderingSupplement, Operands);
  SetLength(FAdvances, FGlyphCount);
  SetLength(FAdvanceKnown, FGlyphCount);
  ReadCharset(TopDict);
  if not FCidKeyed then
  begin
    ReadNames;
    ReadEncoding(TopDict);
    SetLength(FStandardCodeGlyphs, 256);
    for Code := 0 to 255 do
      FStandardCodeGlyphs[Code] := GlyphForName(StandardEncodingName(Code));
  end;
  ReadFontMatrices(TopDict);
  Result := True;
end;

function TCffFontProgram.StringForSid(Sid: LongWord): string;
var
  Item: TFontTable;
  Count: QWord;
  Index: QWord;
begin
  if Sid < StandardStringCount then
    Exit(CffStandardString(Sid));
  Result := '';
  Item := CffIndexItem(FStrings, Sid - StandardStringCount);
  if not Item.Present then
    Exit;
  Count := Item.Length;
  if Count > MaximumNameLength then
    Count := MaximumNameLength;
  SetLength(Result, Count);
  for Index := 1 to Count do
    Result[Index] := Chr(ReadByte(Item, Index - 1));
end;

{ The charset: a SID (or CID) a glyph from glyph 1; glyph 0 is .notdef
  (CID 0). A charset cut short leaves the rest SID 0. }
procedure TCffFontProgram.ReadCharset(const TopDict: TFontTable);
var
  Operands: TDictOperands;
  Offset: QWord;
  Part: TFontTable;
  Format: LongWord;
  Glyph: LongInt;
  Position: QWord;
  First: LongWord;
  Left: LongWord;
  Step: LongWord;
  Cid: LongWord;
begin
  SetLength(FGlyphSids, FGlyphCount);
  for Glyph := 0 to FGlyphCount - 1 do
    FGlyphSids[Glyph] := 0;
  Offset := 0;
  if FindDictOperands(TopDict, OperatorCharset, Operands) and (Operands.Count >= 1) and
     (Operands.Values[0] > 0) and (Operands.Values[0] < Length(FData)) then
    Offset := Trunc(Operands.Values[0]);
  case Offset of
    0:
      for Glyph := 1 to FGlyphCount - 1 do
        if FCidKeyed or (Glyph <= IsoAdobeLastSid) then
          FGlyphSids[Glyph] := Glyph;
    1:
      for Glyph := 1 to FGlyphCount - 1 do
        if Glyph - 1 <= High(ExpertCharsetStrings) then
          FGlyphSids[Glyph] := ExpertCharsetStrings[Glyph - 1];
    2:
      for Glyph := 1 to FGlyphCount - 1 do
        if Glyph - 1 <= High(ExpertSubsetCharsetStrings) then
          FGlyphSids[Glyph] := ExpertSubsetCharsetStrings[Glyph - 1];
  else
    begin
      Part := TablePart(FTable, Offset);
      if Has(Part, 0, 1) then
      begin
        Format := ReadByte(Part, 0);
        Glyph := 1;
        Position := 1;
        if Format = 0 then
          while (Glyph < FGlyphCount) and Has(Part, Position, 2) do
          begin
            FGlyphSids[Glyph] := ReadUnsigned16(Part, Position);
            Inc(Glyph);
            Inc(Position, 2);
          end
        else if Format in [1, 2] then
          while Glyph < FGlyphCount do
          begin
            if not Has(Part, Position, 2 + Format) then
              Break;
            First := ReadUnsigned16(Part, Position);
            if Format = 1 then
              Left := ReadByte(Part, Position + 2)
            else
              Left := ReadUnsigned16(Part, Position + 2);
            Inc(Position, 2 + Format);
            for Step := 0 to Left do
            begin
              if Glyph >= FGlyphCount then
                Break;
              FGlyphSids[Glyph] := First + Step;
              Inc(Glyph);
            end;
          end;
      end;
    end;
  end;
  if FCidKeyed then
  begin
    SetLength(FCidGlyphs, MaximumCid + 1);
    for Cid := 0 to MaximumCid do
      FCidGlyphs[Cid] := -1;
    for Glyph := 0 to FGlyphCount - 1 do
      if (FGlyphSids[Glyph] <= MaximumCid) and (FCidGlyphs[FGlyphSids[Glyph]] < 0) then
        FCidGlyphs[FGlyphSids[Glyph]] := Glyph;
  end;
end;

procedure TCffFontProgram.ReadNames;
var
  Glyph: LongInt;
  Name: string;
begin
  for Glyph := 0 to FGlyphCount - 1 do
  begin
    Name := StringForSid(FGlyphSids[Glyph]);
    if (Name <> '') and (FNames.Find(Name) = nil) then
      FNames.Add(Name, Pointer(PtrInt(Glyph + 1)));
  end;
end;

{ The built-in encoding: a predefined one (code to SID, the glyph of
  that name) or the font's own (codes for glyphs from 1, then
  supplements: more codes for glyphs by SID). }
procedure TCffFontProgram.ReadEncoding(const TopDict: TFontTable);
var
  Operands: TDictOperands;
  Offset: QWord;
  Code: LongInt;
  Sid: LongWord;
  Part: TFontTable;
  Format: LongWord;
  Count: LongWord;
  Item: LongWord;
  Glyph: LongInt;
  First: LongWord;
  Left: LongWord;
  Step: LongWord;
  Position: QWord;
  Supplements: LongWord;
begin
  Offset := 0;
  if FindDictOperands(TopDict, OperatorEncoding, Operands) and (Operands.Count >= 1) and
     (Operands.Values[0] > 0) and (Operands.Values[0] < Length(FData)) then
    Offset := Trunc(Operands.Values[0]);
  if Offset <= 1 then
  begin
    for Code := 0 to 255 do
    begin
      if Offset = 0 then
        Sid := StandardEncodingStrings[Code]
      else
        Sid := ExpertEncodingStrings[Code];
      if Sid <> 0 then
      begin
        FCodeNames[Code] := StringForSid(Sid);
        FCodeGlyphs[Code] := GlyphForName(FCodeNames[Code]);
      end;
    end;
    Exit;
  end;
  Part := TablePart(FTable, Offset);
  if not Has(Part, 0, 2) then
    Exit;
  Format := ReadByte(Part, 0);
  Count := ReadByte(Part, 1);
  Glyph := 1;
  Position := 2;
  case Format and $7F of
    0:
      for Item := 1 to Count do
      begin
        if not Has(Part, Position, 1) then
          Exit;
        Code := ReadByte(Part, Position);
        Inc(Position);
        if Glyph < FGlyphCount then
          FCodeGlyphs[Code] := Glyph;
        Inc(Glyph);
      end;
    1:
      for Item := 1 to Count do
      begin
        if not Has(Part, Position, 2) then
          Exit;
        First := ReadByte(Part, Position);
        Left := ReadByte(Part, Position + 1);
        Inc(Position, 2);
        for Step := 0 to Left do
        begin
          if (First + Step <= 255) and (Glyph < FGlyphCount) then
            FCodeGlyphs[First + Step] := Glyph;
          Inc(Glyph);
        end;
      end;
  else
    Exit;
  end;
  if Format and $80 <> 0 then
  begin
    if not Has(Part, Position, 1) then
      Exit;
    Supplements := ReadByte(Part, Position);
    Inc(Position);
    for Item := 1 to Supplements do
    begin
      if not Has(Part, Position, 3) then
        Break;
      Code := ReadByte(Part, Position);
      FCodeGlyphs[Code] := GlyphForName(StringForSid(ReadUnsigned16(Part, Position + 1)));
      Inc(Position, 3);
    end;
  end;
  for Code := 0 to 255 do
    if FCodeGlyphs[Code] >= 0 then
      FCodeNames[Code] := StringForSid(FGlyphSids[FCodeGlyphs[Code]]);
end;

procedure TCffFontProgram.ReadFontMatrices(const TopDict: TFontTable);
var
  Operands: TDictOperands;
  TopMatrix: TFontMatrix;
  HasTopMatrix: Boolean;
  FontArray: TCffIndex;
  Item: LongWord;
  DictMatrix: TFontMatrix;
  Matrices: array of TFontMatrix;
  ToFirst: TFontMatrix;
begin
  TopMatrix := IdentityFontMatrix(0.001);
  HasTopMatrix := FindDictOperands(TopDict, OperatorFontMatrix, Operands) and
    MatrixFromOperands(Operands, TopMatrix);
  if not HasTopMatrix then
    TopMatrix := IdentityFontMatrix(0.001);
  FFontMatrix := TopMatrix;
  if not FCidKeyed or not FindDictOperands(TopDict, OperatorFontArray, Operands) or (Operands.Count < 1) or
     not (Operands.Values[0] > 0) or (Operands.Values[0] >= Length(FData)) or
     not ReadCffIndex(FTable, Trunc(Operands.Values[0]), False, FontArray) or (FontArray.Count = 0) or
     (FontArray.Count > MaximumFontDicts) then
    Exit;
  SetLength(Matrices, FontArray.Count);
  for Item := 0 to FontArray.Count - 1 do
  begin
    if FindDictOperands(CffIndexItem(FontArray, Item), OperatorFontMatrix, Operands) and
       MatrixFromOperands(Operands, DictMatrix) then
    begin
      if HasTopMatrix then
        Matrices[Item] := ConcatenateMatrices(DictMatrix, TopMatrix)
      else
        Matrices[Item] := DictMatrix;
    end
    else
      Matrices[Item] := TopMatrix;
  end;
  if Abs(Matrices[0][0] * Matrices[0][3] - Matrices[0][1] * Matrices[0][2]) < 1E-15 then
    Exit;
  FFontMatrix := Matrices[0];
  SetLength(FFontDictMoves, FontArray.Count);
  SetLength(FFontDictMatrices, FontArray.Count);
  for Item := 0 to FontArray.Count - 1 do
  begin
    FFontDictMoves[Item] := not SameMatrix(Matrices[Item], Matrices[0]);
    if FFontDictMoves[Item] then
    begin
      { Into text space with its own matrix, back with font DICT 0's. }
      ToFirst := ConcatenateMatrices(Matrices[Item], InvertMatrix(Matrices[0]));
      FFontDictMatrices[Item] := ToFirst;
    end;
  end;
end;

function TCffFontProgram.GlyphCount: LongInt;
begin
  if FLoaded then
    Result := FGlyphCount
  else
    Result := 0;
end;

function TCffFontProgram.GlyphOutline(Glyph: LongInt; out Outline: TGlyphOutline): Boolean;
var
  Context: TCharStringContext;
  Width: TCharStringWidth;
  FontDict: LongInt;
  Advance: Double;
  Matrix: TFontMatrix;
  Index: LongInt;
  X: Double;
  Y: Double;
begin
  ClearOutline(Outline);
  Result := False;
  if not FLoaded or (Glyph < 0) or (Glyph >= FGlyphCount) or
     not CffGlyphContext(FOutlines, Glyph, Context) then
    Exit;
  Context.StandardCodeGlyphs := FStandardCodeGlyphs;
  Result := RunCharStringWithWidth(CffIndexItem(FOutlines.CharStrings, Glyph), Context, Outline, Width);
  FontDict := CffFontDictOf(FOutlines, Glyph);
  if (FontDict < 0) or (FontDict >= Length(FOutlines.NominalWidths)) then
    FontDict := 0;
  if Width.Given then
    Advance := FOutlines.NominalWidths[FontDict] + Width.Value
  else
    Advance := FOutlines.DefaultWidths[FontDict];
  if (FontDict < Length(FFontDictMoves)) and FFontDictMoves[FontDict] then
  begin
    Matrix := FFontDictMatrices[FontDict];
    for Index := 0 to Outline.PointCount - 1 do
    begin
      X := Outline.Points[Index].X;
      Y := Outline.Points[Index].Y;
      Outline.Points[Index].X := Matrix[0] * X + Matrix[2] * Y + Matrix[4];
      Outline.Points[Index].Y := Matrix[1] * X + Matrix[3] * Y + Matrix[5];
    end;
    Advance := Advance * Matrix[0];
  end;
  if Result then
  begin
    FAdvances[Glyph] := Advance;
    FAdvanceKnown[Glyph] := True;
  end;
end;

function TCffFontProgram.GlyphAdvance(Glyph: LongInt): Double;
var
  Outline: TGlyphOutline;
begin
  Result := 0;
  if not FLoaded or (Glyph < 0) or (Glyph >= FGlyphCount) then
    Exit;
  if not FAdvanceKnown[Glyph] then
    GlyphOutline(Glyph, Outline);
  if FAdvanceKnown[Glyph] then
    Result := FAdvances[Glyph];
end;

function TCffFontProgram.GlyphForName(const Name: string): LongInt;
var
  Found: Pointer;
begin
  { Not checking Loaded: Open uses it (the names are empty until then). }
  Result := -1;
  if (Name = '') or (Length(Name) > MaximumNameLength) then
    Exit;
  Found := FNames.Find(Name);
  if Found <> nil then
    Result := LongInt(PtrUInt(Found)) - 1;
end;

function TCffFontProgram.GlyphName(Glyph: LongInt): string;
begin
  Result := '';
  if FLoaded and not FCidKeyed and (Glyph >= 0) and (Glyph < FGlyphCount) then
    Result := StringForSid(FGlyphSids[Glyph]);
end;

function TCffFontProgram.GlyphForBuiltInCode(Code: LongInt): LongInt;
begin
  Result := -1;
  if FLoaded and (Code >= 0) and (Code <= 255) then
    Result := FCodeGlyphs[Code];
end;

function TCffFontProgram.BuiltInCodeName(Code: LongInt): string;
begin
  Result := '';
  if FLoaded and (Code >= 0) and (Code <= 255) then
    Result := FCodeNames[Code];
end;

function TCffFontProgram.GlyphForCid(Cid: LongInt): LongInt;
begin
  Result := -1;
  if FLoaded and FCidKeyed and (Cid >= 0) and (Cid <= MaximumCid) then
    Result := FCidGlyphs[Cid];
end;

function TCffFontProgram.IsCidKeyed: Boolean;
begin
  Result := FLoaded and FCidKeyed;
end;

end.
