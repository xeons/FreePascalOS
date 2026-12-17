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
  Unicode normalization (NFC, NFD, NFKC, NFKD) for
  String.prototype.normalize and the collator, by the algorithm of
  UAX #15: full decomposition, canonical ordering by combining class,
  then canonical composition of starters with the marks after them (not
  across a mark of the same or a higher class). The tables are the
  Unicode Character Database's (Js.UnicodeTextData), read on first use;
  Hangul syllables are computed.
}
unit Js.Normalization;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

type
  TJsNormalForm = (nfC, nfD, nfKC, nfKD);

{ Text normalized to Form (UTF-16). }
function NormalizeText(const Text: UnicodeString; Form: TJsNormalForm): UnicodeString;
{ The canonical combining class of a code point. }
function CombiningClass(CodePoint: LongWord): Byte;

implementation

uses
  SysUtils,
  Js.UnicodeRanges,
  Js.UnicodeTextData;

const
  HangulBase = $AC00;
  HangulCount = 11172;
  LeadBase = $1100;
  LeadCount = 19;
  VowelBase = $1161;
  TrailBase = $11A7;
  VowelCount = 21;
  TrailCount = 28;
  { No code point below this has a combining class or decomposes. }
  FirstNormalizingCodePoint = $A0;

type
  TClassRun = record
    First: LongWord;
    Last: LongWord;
    Value: Byte;
  end;

  TDecomposition = record
    CodePoint: LongWord;
    Compatible: Boolean;
    { Its parts in TNormalizationTables.Parts. }
    First: Integer;
    Count: Integer;
  end;

  { A primary composite by its two parts (first shl 32 or second). }
  TComposition = record
    Pair: QWord;
    Composite: LongWord;
  end;

  TNormalizationTables = class
  public
    Classes: array of TClassRun;
    Decompositions: array of TDecomposition;
    Parts: array of LongWord;
    Compositions: array of TComposition;
  end;

var
  Tables: TNormalizationTables;

procedure ReadClasses(Target: TNormalizationTables);
var
  Reader: TTextReader;
  Count: Integer;
  Next: LongWord;
begin
  Reader := TextReader(CombiningClassData, 0, StrLen(CombiningClassData));
  Count := 0;
  Next := 0;
  while not Reader.AtEnd do
  begin
    if Count >= Length(Target.Classes) then
      SetLength(Target.Classes, Count * 2 + 256);
    Target.Classes[Count].First := Next + Reader.ReadNumber;
    Target.Classes[Count].Last := Target.Classes[Count].First + Reader.ReadNumber;
    Target.Classes[Count].Value := Reader.ReadNumber;
    Next := Target.Classes[Count].Last + 1;
    Inc(Count);
  end;
  SetLength(Target.Classes, Count);
end;

procedure ReadDecompositions(Target: TNormalizationTables);
var
  Reader: TTextReader;
  Count, PartCount, Part: Integer;
  CodePoint, Shape: LongWord;
begin
  Reader := TextReader(DecompositionData, 0, StrLen(DecompositionData));
  Count := 0;
  PartCount := 0;
  CodePoint := High(LongWord);
  while not Reader.AtEnd do
  begin
    if Count >= Length(Target.Decompositions) then
      SetLength(Target.Decompositions, Count * 2 + 1024);
    CodePoint := CodePoint + 1 + Reader.ReadNumber;
    Shape := Reader.ReadNumber;
    Target.Decompositions[Count].CodePoint := CodePoint;
    Target.Decompositions[Count].Compatible := Odd(Shape);
    Target.Decompositions[Count].First := PartCount;
    Target.Decompositions[Count].Count := Shape shr 1;
    for Part := 1 to Shape shr 1 do
    begin
      if PartCount >= Length(Target.Parts) then
        SetLength(Target.Parts, PartCount * 2 + 2048);
      Target.Parts[PartCount] := Reader.ReadNumber;
      Inc(PartCount);
    end;
    Inc(Count);
  end;
  SetLength(Target.Decompositions, Count);
  SetLength(Target.Parts, PartCount);
end;

procedure SortCompositions(var Compositions: array of TComposition);
var
  Gap, Index, Position: Integer;
  Item: TComposition;
begin
  Gap := Length(Compositions) div 2;
  while Gap > 0 do
  begin
    for Index := Gap to High(Compositions) do
    begin
      Item := Compositions[Index];
      Position := Index;
      while (Position >= Gap) and (Compositions[Position - Gap].Pair > Item.Pair) do
      begin
        Compositions[Position] := Compositions[Position - Gap];
        Dec(Position, Gap);
      end;
      Compositions[Position] := Item;
    end;
    Gap := Gap div 2;
  end;
end;

{ The canonical decompositions of two parts that are not excluded from
  composition, by their pair. }
procedure BuildCompositions(Target: TNormalizationTables);
var
  Exclusions: TUnicodeRanges;
  Index, Count: Integer;
  Entry: TDecomposition;
begin
  Exclusions := DecodeRanges(CompositionExclusionData);
  SetLength(Target.Compositions, Length(Target.Decompositions));
  Count := 0;
  for Index := 0 to High(Target.Decompositions) do
  begin
    Entry := Target.Decompositions[Index];
    if not Entry.Compatible and (Entry.Count = 2) and not RangesContain(Exclusions, Entry.CodePoint) then
    begin
      Target.Compositions[Count].Pair := QWord(Target.Parts[Entry.First]) shl 32 or Target.Parts[Entry.First + 1];
      Target.Compositions[Count].Composite := Entry.CodePoint;
      Inc(Count);
    end;
  end;
  SetLength(Target.Compositions, Count);
  SortCompositions(Target.Compositions);
end;

function GetTables: TNormalizationTables;
var
  Made: TNormalizationTables;
begin
  Result := Tables;
  if Result <> nil then
    Exit;
  Made := TNormalizationTables.Create;
  ReadClasses(Made);
  ReadDecompositions(Made);
  BuildCompositions(Made);
  Result := TNormalizationTables(InterlockedCompareExchange(Pointer(Tables), Pointer(Made), nil));
  if Result = nil then
    Result := Made
  else
    Made.Free;
end;

function CombiningClass(CodePoint: LongWord): Byte;
var
  Classes: array of TClassRun;
  Low, High, Middle: Integer;
begin
  if CodePoint < $300 then
    Exit(0);
  Classes := GetTables.Classes;
  Low := 0;
  High := System.High(Classes);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if CodePoint < Classes[Middle].First then
      High := Middle - 1
    else if CodePoint > Classes[Middle].Last then
      Low := Middle + 1
    else
      Exit(Classes[Middle].Value);
  end;
  Result := 0;
end;

function FindDecomposition(Source: TNormalizationTables; CodePoint: LongWord): Integer;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := System.High(Source.Decompositions);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if CodePoint < Source.Decompositions[Middle].CodePoint then
      High := Middle - 1
    else if CodePoint > Source.Decompositions[Middle].CodePoint then
      Low := Middle + 1
    else
      Exit(Middle);
  end;
  Result := -1;
end;

type
  TPointList = array of LongWord;

procedure AppendPoint(var Points: TPointList; var Count: Integer; CodePoint: LongWord);
begin
  if Count >= Length(Points) then
    SetLength(Points, Length(Points) * 2 + 16);
  Points[Count] := CodePoint;
  Inc(Count);
end;

procedure Decompose(Source: TNormalizationTables; CodePoint: LongWord; Compatible: Boolean; var Points: TPointList;
  var Count: Integer);
var
  Index, Part: Integer;
  SyllableIndex: LongWord;
begin
  if CodePoint < FirstNormalizingCodePoint then
  begin
    AppendPoint(Points, Count, CodePoint);
    Exit;
  end;
  if (CodePoint >= HangulBase) and (CodePoint < HangulBase + HangulCount) then
  begin
    SyllableIndex := CodePoint - HangulBase;
    AppendPoint(Points, Count, LeadBase + SyllableIndex div (VowelCount * TrailCount));
    AppendPoint(Points, Count, VowelBase + (SyllableIndex mod (VowelCount * TrailCount)) div TrailCount);
    if SyllableIndex mod TrailCount <> 0 then
      AppendPoint(Points, Count, TrailBase + SyllableIndex mod TrailCount);
    Exit;
  end;
  Index := FindDecomposition(Source, CodePoint);
  if (Index >= 0) and (Compatible or not Source.Decompositions[Index].Compatible) then
  begin
    for Part := 0 to Source.Decompositions[Index].Count - 1 do
      Decompose(Source, Source.Parts[Source.Decompositions[Index].First + Part], Compatible, Points, Count);
    Exit;
  end;
  AppendPoint(Points, Count, CodePoint);
end;

{ Canonical ordering: marks sorted by class between starters (stable). }
procedure ReorderMarks(var Points: TPointList; Count: Integer);
var
  Index, Position: Integer;
  Point: LongWord;
  PointClass: Byte;
begin
  for Index := 1 to Count - 1 do
  begin
    Point := Points[Index];
    PointClass := CombiningClass(Point);
    if PointClass = 0 then
      Continue;
    Position := Index - 1;
    while (Position >= 0) and (CombiningClass(Points[Position]) > PointClass) do
    begin
      Points[Position + 1] := Points[Position];
      Dec(Position);
    end;
    Points[Position + 1] := Point;
  end;
end;

{ The primary composite of a pair (0: none). }
function ComposePair(Source: TNormalizationTables; First, Second: LongWord): LongWord;
var
  Pair: QWord;
  Low, High, Middle: Integer;
begin
  if (First >= LeadBase) and (First < LeadBase + LeadCount) and (Second >= VowelBase) and
    (Second < VowelBase + VowelCount) then
    Exit(HangulBase + ((First - LeadBase) * VowelCount + (Second - VowelBase)) * TrailCount);
  if (First >= HangulBase) and (First < HangulBase + HangulCount) and ((First - HangulBase) mod TrailCount = 0) and
    (Second > TrailBase) and (Second < TrailBase + TrailCount) then
    Exit(First + (Second - TrailBase));
  Pair := QWord(First) shl 32 or Second;
  Low := 0;
  High := System.High(Source.Compositions);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Pair < Source.Compositions[Middle].Pair then
      High := Middle - 1
    else if Pair > Source.Compositions[Middle].Pair then
      Low := Middle + 1
    else
      Exit(Source.Compositions[Middle].Composite);
  end;
  Result := 0;
end;

procedure Compose(Source: TNormalizationTables; var Points: TPointList; var Count: Integer);
var
  Index, Output, Starter: Integer;
  LastClass, PointClass: Integer;
  Composite: LongWord;
begin
  if Count = 0 then
    Exit;
  Starter := -1;
  LastClass := 256;
  if CombiningClass(Points[0]) = 0 then
  begin
    Starter := 0;
    LastClass := 0;
  end;
  Output := 1;
  for Index := 1 to Count - 1 do
  begin
    PointClass := CombiningClass(Points[Index]);
    if (Starter >= 0) and ((LastClass < PointClass) or ((LastClass = 0) and (Output - 1 = Starter))) then
    begin
      Composite := ComposePair(Source, Points[Starter], Points[Index]);
      if Composite <> 0 then
      begin
        Points[Starter] := Composite;
        Continue;
      end;
    end;
    if PointClass = 0 then
      Starter := Output;
    LastClass := PointClass;
    Points[Output] := Points[Index];
    Inc(Output);
  end;
  Count := Output;
end;

function PointsToText(const Points: TPointList; Count: Integer): UnicodeString;
var
  Index, Length_: Integer;
  CodePoint: LongWord;
begin
  Length_ := 0;
  for Index := 0 to Count - 1 do
    if Points[Index] >= $10000 then
      Inc(Length_, 2)
    else
      Inc(Length_);
  SetLength(Result, Length_);
  Length_ := 0;
  for Index := 0 to Count - 1 do
  begin
    CodePoint := Points[Index];
    Inc(Length_);
    if CodePoint >= $10000 then
    begin
      Dec(CodePoint, $10000);
      Result[Length_] := WideChar($D800 + (CodePoint shr 10));
      Inc(Length_);
      Result[Length_] := WideChar($DC00 + (CodePoint and $3FF));
    end
    else
      Result[Length_] := WideChar(CodePoint);
  end;
end;

function NormalizeText(const Text: UnicodeString; Form: TJsNormalForm): UnicodeString;
var
  Source: TNormalizationTables;
  Points: TPointList;
  Count, Index: Integer;
  CodePoint: LongWord;
  Plain: Boolean;
begin
  Plain := True;
  for Index := 1 to Length(Text) do
    if Ord(Text[Index]) >= FirstNormalizingCodePoint then
    begin
      Plain := False;
      Break;
    end;
  if Plain then
    Exit(Text);
  Source := GetTables;
  Points := nil;
  SetLength(Points, Length(Text) + 16);
  Count := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := Ord(Text[Index]);
    if (CodePoint >= $D800) and (CodePoint <= $DBFF) and (Index < Length(Text)) and (Ord(Text[Index + 1]) >= $DC00) and
      (Ord(Text[Index + 1]) <= $DFFF) then
    begin
      CodePoint := $10000 + ((CodePoint - $D800) shl 10) + (Ord(Text[Index + 1]) - $DC00);
      Inc(Index);
    end;
    Decompose(Source, CodePoint, Form in [nfKC, nfKD], Points, Count);
    Inc(Index);
  end;
  ReorderMarks(Points, Count);
  if Form in [nfC, nfKC] then
    Compose(Source, Points, Count);
  Result := PointsToText(Points, Count);
end;

finalization
  Tables.Free;
end.
