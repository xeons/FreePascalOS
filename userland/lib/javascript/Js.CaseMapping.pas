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
  Unicode's full case mapping of JavaScript strings (UTF-16 that may
  hold lone surrogates, which stay as they are): the mappings of
  UnicodeData.txt and SpecialCasing.txt without conditions
  (Js.UnicodeTextData, read on first use), and the Final_Sigma
  condition of the capital sigma. The languages' conditions are
  Js.Intl.CaseMapping's.
}
unit Js.CaseMapping;

{$mode objfpc}
{$H+}
{$R-}{$Q-}

interface

function JsLowerCase(const Text: UnicodeString): UnicodeString;
function JsUpperCase(const Text: UnicodeString): UnicodeString;
{ Whether the code unit is a surrogate (half of a pair, or alone). }
function IsSurrogateUnit(Code: LongWord): Boolean; inline;

implementation

uses
  SysUtils,
  Js.UnicodeRanges,
  Js.UnicodeProperties,
  Js.UnicodeTextData;

type
  TFullMapping = record
    CodePoint: LongWord;
    { What it maps to in TCaseMappingTables.Parts. }
    First: Integer;
    Count: Integer;
  end;
  TFullMappings = array of TFullMapping;

  TCaseMappingTables = class
  public
    Mappings: array[Boolean] of TFullMappings;
    Parts: array of LongWord;
    PartCount: Integer;
    CaseIgnorable: TUnicodeRanges;
    Cased: TUnicodeRanges;
  end;

var
  Tables: TCaseMappingTables;

function IsSurrogateUnit(Code: LongWord): Boolean;
begin
  Result := (Code >= $D800) and (Code <= $DFFF);
end;

procedure ReadMappings(Target: TCaseMappingTables; Text: PChar; out Mappings: TFullMappings);
var
  Reader: TTextReader;
  Count, Part, PartsOfEntry: Integer;
  CodePoint, Difference: LongWord;
begin
  Mappings := nil;
  Reader := TextReader(Text, 0, StrLen(Text));
  Count := 0;
  CodePoint := High(LongWord);
  while not Reader.AtEnd do
  begin
    if Count >= Length(Mappings) then
      SetLength(Mappings, Count * 2 + 1024);
    CodePoint := CodePoint + 1 + Reader.ReadNumber;
    PartsOfEntry := Reader.ReadNumber;
    Mappings[Count].CodePoint := CodePoint;
    Mappings[Count].First := Target.PartCount;
    Mappings[Count].Count := PartsOfEntry;
    for Part := 1 to PartsOfEntry do
    begin
      Difference := Reader.ReadNumber;
      if Target.PartCount >= Length(Target.Parts) then
        SetLength(Target.Parts, Target.PartCount * 2 + 2048);
      if (Difference and 1) = 0 then
        Target.Parts[Target.PartCount] := CodePoint + (Difference shr 1)
      else
        Target.Parts[Target.PartCount] := CodePoint - (Difference shr 1) - 1;
      Inc(Target.PartCount);
    end;
    Inc(Count);
  end;
  SetLength(Mappings, Count);
end;

function GetTables: TCaseMappingTables;
var
  Made: TCaseMappingTables;
begin
  Result := Tables;
  if Result <> nil then
    Exit;
  Made := TCaseMappingTables.Create;
  ReadMappings(Made, LowercaseData, Made.Mappings[False]);
  ReadMappings(Made, UppercaseData, Made.Mappings[True]);
  BinaryPropertyRanges('Case_Ignorable', Made.CaseIgnorable);
  BinaryPropertyRanges('Cased', Made.Cased);
  Result := TCaseMappingTables(InterlockedCompareExchange(Pointer(Tables), Pointer(Made), nil));
  if Result = nil then
    Result := Made
  else
    Made.Free;
end;

function FindMapping(const Mappings: TFullMappings; CodePoint: LongWord): Integer;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := System.High(Mappings);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if CodePoint < Mappings[Middle].CodePoint then
      High := Middle - 1
    else if CodePoint > Mappings[Middle].CodePoint then
      Low := Middle + 1
    else
      Exit(Middle);
  end;
  Result := -1;
end;

function CodePointAt(const Text: UnicodeString; Index: Integer; out Size: Integer): LongWord;
begin
  Result := Ord(Text[Index]);
  Size := 1;
  if (Result >= $D800) and (Result <= $DBFF) and (Index < Length(Text)) and (Ord(Text[Index + 1]) >= $DC00) and
    (Ord(Text[Index + 1]) <= $DFFF) then
  begin
    Result := $10000 + ((Result - $D800) shl 10) + (Ord(Text[Index + 1]) - $DC00);
    Size := 2;
  end;
end;

{ The Final_Sigma condition of the capital sigma at Index: a cased
  letter before it and none after it, case-ignorable ones skipped. }
function IsFinalSigma(Source: TCaseMappingTables; const Text: UnicodeString; Index: Integer): Boolean;
var
  Position, Size: Integer;
  CodePoint: LongWord;
  Before: Boolean;
begin
  Before := False;
  Position := Index - 1;
  while Position >= 1 do
  begin
    if (Position > 1) and (Ord(Text[Position]) >= $DC00) and (Ord(Text[Position]) <= $DFFF) and
      (Ord(Text[Position - 1]) >= $D800) and (Ord(Text[Position - 1]) <= $DBFF) then
      Dec(Position);
    CodePoint := CodePointAt(Text, Position, Size);
    if not RangesContain(Source.CaseIgnorable, CodePoint) then
    begin
      Before := RangesContain(Source.Cased, CodePoint);
      Break;
    end;
    Dec(Position);
  end;
  if not Before then
    Exit(False);
  Position := Index + 1;
  while Position <= Length(Text) do
  begin
    CodePoint := CodePointAt(Text, Position, Size);
    if not RangesContain(Source.CaseIgnorable, CodePoint) then
      Exit(not RangesContain(Source.Cased, CodePoint));
    Inc(Position, Size);
  end;
  Result := True;
end;

procedure AppendCodePoint(var Output: UnicodeString; var Count: Integer; CodePoint: LongWord);
begin
  if Count + 2 > Length(Output) then
    SetLength(Output, Length(Output) * 2 + 16);
  Inc(Count);
  if CodePoint >= $10000 then
  begin
    Dec(CodePoint, $10000);
    Output[Count] := WideChar($D800 + (CodePoint shr 10));
    Inc(Count);
    Output[Count] := WideChar($DC00 + (CodePoint and $3FF));
  end
  else
    Output[Count] := WideChar(CodePoint);
end;

function MapCase(const Text: UnicodeString; Upper: Boolean): UnicodeString;
var
  Source: TCaseMappingTables;
  Index, Size, Count, Found, Part: Integer;
  CodePoint: LongWord;
begin
  Source := GetTables;
  SetLength(Result, Length(Text));
  Count := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := CodePointAt(Text, Index, Size);
    if not Upper and (CodePoint = $03A3) then
    begin
      if IsFinalSigma(Source, Text, Index) then
        AppendCodePoint(Result, Count, $03C2)
      else
        AppendCodePoint(Result, Count, $03C3);
    end
    else
    begin
      Found := FindMapping(Source.Mappings[Upper], CodePoint);
      if Found < 0 then
        AppendCodePoint(Result, Count, CodePoint)
      else
        for Part := 0 to Source.Mappings[Upper][Found].Count - 1 do
          AppendCodePoint(Result, Count, Source.Parts[Source.Mappings[Upper][Found].First + Part]);
    end;
    Inc(Index, Size);
  end;
  SetLength(Result, Count);
end;

function JsLowerCase(const Text: UnicodeString): UnicodeString;
begin
  Result := MapCase(Text, False);
end;

function JsUpperCase(const Text: UnicodeString): UnicodeString;
begin
  Result := MapCase(Text, True);
end;

finalization
  Tables.Free;
end.
