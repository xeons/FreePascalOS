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
  Type 1 font programs, as PDF files embed them (FontFile), written
  from Adobe's Type 1 Font Format.

  Pdf.Type1Files finds the clear text and decrypts the private part.
  From the clear text come the FontMatrix and the built-in encoding
  (StandardEncoding, or an array filled by "dup code /name put"); from
  the private part lenIV (default 4), the Subrs (dup index length RD
  bytes NP) and the CharStrings (/name length RD bytes ND), whatever
  words the font uses for RD, NP and ND. Each charstring and
  subroutine is decrypted once, at load; glyphs are numbered in the
  order the CharStrings give them, but .notdef is glyph 0.
  Pdf.Type1CharStrings runs them into outlines and advances (the hsbw
  or sbw width).

  Fonts in PDF files are often damaged: what cannot be read is left out
  (a font with no glyph at all fails to load).
}
unit Pdf.Type1Fonts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Contnrs,
  Font.Outlines,
  Pdf.FontPrograms,
  Pdf.Type1CharStrings;

type
  TType1FontProgram = class(TPdfFontProgram)
  private
    FLoaded: Boolean;
    FContext: TType1CharStringContext;
    FGlyphNames: array of string;
    { Glyph + 1 by name. }
    FNames: TFPHashList;
    FCodeNames: array[0..255] of string;
    FAdvances: array of Double;
    FAdvanceKnown: array of Boolean;
    function Open(const Data: TBytes; Length1: LongInt): Boolean;
    procedure ReadClearText(const ClearText: TBytes);
    function ReadPrivatePart(const PrivatePart: TBytes): Boolean;
  public
    { Data is the FontFile stream's data; Length1 and Length2 the
      lengths of its clear text and encrypted part as the stream gives
      them, often wrong: the parts are found by looking, Length1 used
      only when there is no "eexec", Length2 not at all. }
    constructor Create(const Data: TBytes; Length1: LongInt = 0; Length2: LongInt = 0);
    destructor Destroy; override;
    { The program in Data, or nil if it is broken. }
    class function Load(const Data: TBytes; Length1: LongInt = 0; Length2: LongInt = 0): TType1FontProgram;
    function GlyphCount: LongInt; override;
    function GlyphOutline(Glyph: LongInt; out Outline: TGlyphOutline): Boolean; override;
    function GlyphAdvance(Glyph: LongInt): Double; override;
    function GlyphForName(const Name: string): LongInt; override;
    function GlyphName(Glyph: LongInt): string; override;
    function GlyphForBuiltInCode(Code: LongInt): LongInt; override;
    function BuiltInCodeName(Code: LongInt): string; override;
    property Loaded: Boolean read FLoaded;
  end;

implementation

uses
  Pdf.CffStandardData,
  Pdf.Type1Files;

const
  MaximumGlyphs = 65536;
  MaximumSubroutines = 65536;
  MaximumNameLength = 255;
  DefaultLenIV = 4;

type
  TByteRange = record
    Start: LongInt;
    Count: LongInt;
  end;

constructor TType1FontProgram.Create(const Data: TBytes; Length1, Length2: LongInt);
begin
  inherited Create;
  FNames := TFPHashList.Create;
  FLoaded := Open(Data, Length1);
end;

destructor TType1FontProgram.Destroy;
begin
  FNames.Free;
  inherited Destroy;
end;

class function TType1FontProgram.Load(const Data: TBytes; Length1, Length2: LongInt): TType1FontProgram;
begin
  Result := TType1FontProgram.Create(Data, Length1, Length2);
  if not Result.Loaded then
    FreeAndNil(Result);
end;

function TType1FontProgram.Open(const Data: TBytes; Length1: LongInt): Boolean;
var
  ClearText: TBytes;
  PrivatePart: TBytes;
  Code: LongInt;
  Notdef: LongInt;
  Name: string;
  CharString: TBytes;
begin
  Result := False;
  if not SplitType1Program(Data, Length1, ClearText, PrivatePart) then
    Exit;
  ReadClearText(ClearText);
  if not ReadPrivatePart(PrivatePart) or (Length(FGlyphNames) = 0) then
    Exit;
  { .notdef first. }
  Notdef := GlyphForName('.notdef');
  if Notdef > 0 then
  begin
    Name := FGlyphNames[Notdef];
    FGlyphNames[Notdef] := FGlyphNames[0];
    FGlyphNames[0] := Name;
    CharString := FContext.CharStrings[Notdef];
    FContext.CharStrings[Notdef] := FContext.CharStrings[0];
    FContext.CharStrings[0] := CharString;
    FNames.Clear;
    for Code := 0 to High(FGlyphNames) do
      if FNames.Find(FGlyphNames[Code]) = nil then
        FNames.Add(FGlyphNames[Code], Pointer(PtrUInt(Code + 1)));
  end;
  SetLength(FContext.StandardCodeGlyphs, 256);
  for Code := 0 to 255 do
    FContext.StandardCodeGlyphs[Code] := GlyphForName(StandardEncodingName(Code));
  SetLength(FAdvances, Length(FGlyphNames));
  SetLength(FAdvanceKnown, Length(FGlyphNames));
  Result := True;
end;

{ The FontMatrix and the encoding. }
procedure TType1FontProgram.ReadClearText(const ClearText: TBytes);
var
  Scanner: TPostScriptScanner;
  Token: string;
  Matrix: TFontMatrix;
  Index: LongInt;
  Usable: Boolean;
  Value: Double;
  Code: Double;
begin
  StartScanner(Scanner, ClearText);
  repeat
    Token := NextToken(Scanner);
    if Token = '/FontMatrix' then
    begin
      Token := NextToken(Scanner);
      if (Token <> '[') and (Token <> '{') then
        Continue;
      Usable := True;
      for Index := 0 to 5 do
        if not NextNumber(Scanner, Value) or not (Abs(Value) < 1E6) then
          Usable := False
        else
          Matrix[Index] := Value;
      if Usable and (Abs(Matrix[0] * Matrix[3] - Matrix[1] * Matrix[2]) > 1E-15) then
        FFontMatrix := Matrix;
    end
    else if Token = '/Encoding' then
    begin
      Token := NextToken(Scanner);
      if Token = 'StandardEncoding' then
      begin
        for Index := 0 to 255 do
          FCodeNames[Index] := StandardEncodingName(Index);
        Continue;
      end;
      { dup code /name put ... def }
      repeat
        Token := NextToken(Scanner);
        if Token = 'dup' then
        begin
          Token := NextToken(Scanner);
          if not TokenNumber(Token, Code) or (Code < 0) or (Code > 255) then
            Continue;
          Token := NextToken(Scanner);
          if (Length(Token) > 1) and (Token[1] = '/') then
            FCodeNames[Trunc(Code)] := Copy(Token, 2, Length(Token));
        end;
      until (Token = '') or (Token = 'def') or (Token = 'readonly');
    end;
  until Token = '';
end;

{ Reads the binary after an RD word: one space, then Count bytes. }
function ReadBinary(var Scanner: TPostScriptScanner; Count: Double; out Range: TByteRange): Boolean;
begin
  Result := False;
  if (Count < 0) or (Count > Length(Scanner.Data)) then
    Exit;
  NextToken(Scanner);
  Range.Start := Scanner.Position + 1;
  Range.Count := Trunc(Count);
  if Range.Start + Range.Count > Length(Scanner.Data) then
    Exit;
  Scanner.Position := Range.Start + Range.Count;
  Result := True;
end;

function TType1FontProgram.ReadPrivatePart(const PrivatePart: TBytes): Boolean;
var
  Scanner: TPostScriptScanner;
  Token: string;
  Before: LongInt;
  Value: Double;
  Count: Double;
  LenIV: LongInt;
  SubroutineRanges: array of TByteRange;
  GlyphRanges: array of TByteRange;
  Names: array of string;
  Range: TByteRange;
  Index: LongInt;
  GlyphTotal: LongInt;
begin
  Result := False;
  LenIV := DefaultLenIV;
  SubroutineRanges := nil;
  GlyphTotal := 0;
  SetLength(GlyphRanges, 64);
  SetLength(Names, 64);
  StartScanner(Scanner, PrivatePart);
  repeat
    Token := NextToken(Scanner);
    if Token = '/lenIV' then
    begin
      if NextNumber(Scanner, Value) and (Value >= -1) and (Value < 256) then
        LenIV := Trunc(Value);
    end
    else if (Token = '/Subrs') and (SubroutineRanges = nil) then
    begin
      if not NextNumber(Scanner, Count) or (Count < 0) or (Count > MaximumSubroutines) then
        Continue;
      SetLength(SubroutineRanges, Trunc(Count));
      for Index := 0 to High(SubroutineRanges) do
        SubroutineRanges[Index].Count := -1;
      { dup index length RD bytes NP, until something else comes. }
      repeat
        Before := Scanner.Position;
        Token := NextToken(Scanner);
        if Token = 'dup' then
        begin
          if not NextNumber(Scanner, Value) or not NextNumber(Scanner, Count) or
             not ReadBinary(Scanner, Count, Range) then
            Break;
          if (Value >= 0) and (Value < Length(SubroutineRanges)) then
            SubroutineRanges[Trunc(Value)] := Range;
        end
        else if (Token <> 'array') and (Token <> 'NP') and (Token <> '|') and (Token <> 'noaccess') and
           (Token <> 'put') and (Token <> 'readonly') then
        begin
          Scanner.Position := Before;
          Break;
        end;
      until Token = '';
    end
    else if (Token = '/CharStrings') and (GlyphTotal = 0) then
    begin
      { /name length RD bytes ND, until end. }
      repeat
        Token := NextToken(Scanner);
        if (Length(Token) > 1) and (Token[1] = '/') then
        begin
          if not NextNumber(Scanner, Count) or not ReadBinary(Scanner, Count, Range) then
            Break;
          if GlyphTotal >= MaximumGlyphs then
            Break;
          if GlyphTotal = Length(GlyphRanges) then
          begin
            SetLength(GlyphRanges, 2 * GlyphTotal);
            SetLength(Names, 2 * GlyphTotal);
          end;
          GlyphRanges[GlyphTotal] := Range;
          Names[GlyphTotal] := Copy(Token, 2, MaximumNameLength);
          Inc(GlyphTotal);
        end;
      until (Token = '') or (Token = 'end');
    end;
  until (Token = '') or (Token = 'closefile');
  SetLength(FContext.Subroutines, Length(SubroutineRanges));
  for Index := 0 to High(SubroutineRanges) do
    if SubroutineRanges[Index].Count >= 0 then
      FContext.Subroutines[Index] := DecryptType1(PrivatePart, SubroutineRanges[Index].Start,
        SubroutineRanges[Index].Count, CharStringKey, LenIV);
  SetLength(FGlyphNames, GlyphTotal);
  SetLength(FContext.CharStrings, GlyphTotal);
  for Index := 0 to GlyphTotal - 1 do
  begin
    FGlyphNames[Index] := Names[Index];
    FContext.CharStrings[Index] := DecryptType1(PrivatePart, GlyphRanges[Index].Start, GlyphRanges[Index].Count,
      CharStringKey, LenIV);
    if FNames.Find(Names[Index]) = nil then
      FNames.Add(Names[Index], Pointer(PtrUInt(Index + 1)));
  end;
  Result := GlyphTotal > 0;
end;

function TType1FontProgram.GlyphCount: LongInt;
begin
  Result := Length(FGlyphNames);
end;

function TType1FontProgram.GlyphOutline(Glyph: LongInt; out Outline: TGlyphOutline): Boolean;
var
  Advance: Double;
begin
  ClearOutline(Outline);
  Result := False;
  if not FLoaded or (Glyph < 0) or (Glyph >= Length(FGlyphNames)) then
    Exit;
  Result := RunType1CharString(FContext, Glyph, Outline, Advance);
  if Result then
  begin
    FAdvances[Glyph] := Advance;
    FAdvanceKnown[Glyph] := True;
  end;
end;

function TType1FontProgram.GlyphAdvance(Glyph: LongInt): Double;
var
  Outline: TGlyphOutline;
begin
  Result := 0;
  if not FLoaded or (Glyph < 0) or (Glyph >= Length(FGlyphNames)) then
    Exit;
  if not FAdvanceKnown[Glyph] then
    GlyphOutline(Glyph, Outline);
  if FAdvanceKnown[Glyph] then
    Result := FAdvances[Glyph];
end;

function TType1FontProgram.GlyphForName(const Name: string): LongInt;
var
  Found: Pointer;
begin
  { Not checking Loaded: Open uses it. }
  Result := -1;
  if (Name = '') or (Length(Name) > MaximumNameLength) then
    Exit;
  Found := FNames.Find(Name);
  if Found <> nil then
    Result := LongInt(PtrUInt(Found)) - 1;
end;

function TType1FontProgram.GlyphName(Glyph: LongInt): string;
begin
  Result := '';
  if FLoaded and (Glyph >= 0) and (Glyph < Length(FGlyphNames)) then
    Result := FGlyphNames[Glyph];
end;

function TType1FontProgram.GlyphForBuiltInCode(Code: LongInt): LongInt;
begin
  Result := -1;
  if FLoaded and (Code >= 0) and (Code <= 255) then
    Result := GlyphForName(FCodeNames[Code]);
end;

function TType1FontProgram.BuiltInCodeName(Code: LongInt): string;
begin
  Result := '';
  if FLoaded and (Code >= 0) and (Code <= 255) then
    Result := FCodeNames[Code];
end;

end.
