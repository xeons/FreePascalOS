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
  Sets of code points as sorted, disjoint, non-adjacent ranges, and the
  set operations the regular expressions' classes are built with.
  Routines that take a set expect it normalized (NormalizeRanges) and
  give normalized sets.
}
unit Js.UnicodeRanges;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

const
  HighestCodePoint = $10FFFF;

type
  TUnicodeRange = record
    First: LongWord;
    Last: LongWord;
  end;

  TUnicodeRanges = array of TUnicodeRange;

  { Collects ranges in any order; Finish gives them normalized. }
  TUnicodeRangeBuilder = record
    Ranges: TUnicodeRanges;
    Count: Integer;
    procedure Add(First, Last: LongWord);
    procedure AddRanges(const Other: TUnicodeRanges);
    function Finish: TUnicodeRanges;
  end;

{ Sorts and merges overlapping and adjacent ranges. }
procedure NormalizeRanges(var Ranges: TUnicodeRanges);
function RangesContain(const Ranges: TUnicodeRanges; Code: LongWord): Boolean;
function UnionOfRanges(const Left, Right: TUnicodeRanges): TUnicodeRanges;
function IntersectionOfRanges(const Left, Right: TUnicodeRanges): TUnicodeRanges;
function DifferenceOfRanges(const Left, Right: TUnicodeRanges): TUnicodeRanges;
{ Every code point (0 to U+10FFFF) not in Ranges. }
function ComplementOfRanges(const Ranges: TUnicodeRanges): TUnicodeRanges;
function SingleRange(First, Last: LongWord): TUnicodeRanges;

type
  { Reads the numbers of the generated Unicode tables
    (Js.UnicodePropertyData, Js.UnicodeTextData): each a little-endian
    run of 5-bit digits, a character from '0' on, 32 added to every
    digit but the last. }
  TTextReader = record
    Text: PChar;
    Position: Integer;
    Limit: Integer;
    function AtEnd: Boolean; inline;
    function ReadNumber: LongWord;
  end;

function TextReader(Text: PChar; First, Limit: Integer): TTextReader;
{ A whole table text of ranges (each the gap after the range before and
  its length less one). }
function DecodeRanges(Text: PChar): TUnicodeRanges;

implementation

uses
  SysUtils;

function TTextReader.AtEnd: Boolean;
begin
  Result := Position >= Limit;
end;

function TTextReader.ReadNumber: LongWord;
var
  Digit: LongWord;
  Shift: Integer;
begin
  Result := 0;
  Shift := 0;
  repeat
    Digit := LongWord(Ord(Text[Position]) - 48);
    Inc(Position);
    Result := Result or ((Digit and 31) shl Shift);
    Inc(Shift, 5);
  until Digit < 32;
end;

function TextReader(Text: PChar; First, Limit: Integer): TTextReader;
begin
  Result.Text := Text;
  Result.Position := First;
  Result.Limit := Limit;
end;

function DecodeRanges(Text: PChar): TUnicodeRanges;
var
  Reader: TTextReader;
  Count: Integer;
  Next: LongWord;
begin
  Result := nil;
  Reader := TextReader(Text, 0, StrLen(Text));
  Count := 0;
  Next := 0;
  while not Reader.AtEnd do
  begin
    if Count >= Length(Result) then
      SetLength(Result, Count * 2 + 16);
    Result[Count].First := Next + Reader.ReadNumber;
    Result[Count].Last := Result[Count].First + Reader.ReadNumber;
    Next := Result[Count].Last + 1;
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

procedure TUnicodeRangeBuilder.Add(First, Last: LongWord);
begin
  if Count >= Length(Ranges) then
    SetLength(Ranges, Count * 2 + 16);
  Ranges[Count].First := First;
  Ranges[Count].Last := Last;
  Inc(Count);
end;

procedure TUnicodeRangeBuilder.AddRanges(const Other: TUnicodeRanges);
var
  Index: Integer;
begin
  for Index := 0 to High(Other) do
    Add(Other[Index].First, Other[Index].Last);
end;

function TUnicodeRangeBuilder.Finish: TUnicodeRanges;
begin
  SetLength(Ranges, Count);
  NormalizeRanges(Ranges);
  Result := Ranges;
  Ranges := nil;
  Count := 0;
end;

procedure SortRanges(var Ranges: TUnicodeRanges; Low, High: Integer);
var
  Left, Right: Integer;
  Pivot: LongWord;
  Swap: TUnicodeRange;
begin
  while Low < High do
  begin
    Pivot := Ranges[(Low + High) div 2].First;
    Left := Low;
    Right := High;
    while Left <= Right do
    begin
      while Ranges[Left].First < Pivot do
        Inc(Left);
      while Ranges[Right].First > Pivot do
        Dec(Right);
      if Left <= Right then
      begin
        Swap := Ranges[Left];
        Ranges[Left] := Ranges[Right];
        Ranges[Right] := Swap;
        Inc(Left);
        Dec(Right);
      end;
    end;
    { Recurse into the smaller part, loop on the larger. }
    if Right - Low < High - Left then
    begin
      SortRanges(Ranges, Low, Right);
      Low := Left;
    end
    else
    begin
      SortRanges(Ranges, Left, High);
      High := Right;
    end;
  end;
end;

procedure NormalizeRanges(var Ranges: TUnicodeRanges);
var
  Index, Count: Integer;
  Sorted: Boolean;
begin
  if Length(Ranges) < 2 then
    Exit;
  Sorted := True;
  for Index := 1 to High(Ranges) do
    if Ranges[Index].First <= Ranges[Index - 1].Last + 1 then
    begin
      Sorted := False;
      Break;
    end;
  if Sorted then
    Exit;
  SortRanges(Ranges, 0, High(Ranges));
  Count := 1;
  for Index := 1 to High(Ranges) do
  begin
    if Ranges[Index].First <= Ranges[Count - 1].Last + 1 then
    begin
      if Ranges[Index].Last > Ranges[Count - 1].Last then
        Ranges[Count - 1].Last := Ranges[Index].Last;
    end
    else
    begin
      Ranges[Count] := Ranges[Index];
      Inc(Count);
    end;
  end;
  SetLength(Ranges, Count);
end;

function RangesContain(const Ranges: TUnicodeRanges; Code: LongWord): Boolean;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := System.High(Ranges);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Code < Ranges[Middle].First then
      High := Middle - 1
    else if Code > Ranges[Middle].Last then
      Low := Middle + 1
    else
      Exit(True);
  end;
  Result := False;
end;

function UnionOfRanges(const Left, Right: TUnicodeRanges): TUnicodeRanges;
var
  Builder: TUnicodeRangeBuilder;
begin
  Builder := Default(TUnicodeRangeBuilder);
  Builder.AddRanges(Left);
  Builder.AddRanges(Right);
  Result := Builder.Finish;
end;

function IntersectionOfRanges(const Left, Right: TUnicodeRanges): TUnicodeRanges;
var
  Builder: TUnicodeRangeBuilder;
  LeftIndex, RightIndex: Integer;
  First, Last: LongWord;
begin
  Builder := Default(TUnicodeRangeBuilder);
  LeftIndex := 0;
  RightIndex := 0;
  while (LeftIndex < Length(Left)) and (RightIndex < Length(Right)) do
  begin
    First := Left[LeftIndex].First;
    if Right[RightIndex].First > First then
      First := Right[RightIndex].First;
    Last := Left[LeftIndex].Last;
    if Right[RightIndex].Last < Last then
      Last := Right[RightIndex].Last;
    if First <= Last then
      Builder.Add(First, Last);
    if Left[LeftIndex].Last < Right[RightIndex].Last then
      Inc(LeftIndex)
    else
      Inc(RightIndex);
  end;
  Result := Builder.Finish;
end;

function ComplementOfRanges(const Ranges: TUnicodeRanges): TUnicodeRanges;
var
  Builder: TUnicodeRangeBuilder;
  Index: Integer;
  Next: LongWord;
begin
  Builder := Default(TUnicodeRangeBuilder);
  Next := 0;
  for Index := 0 to High(Ranges) do
  begin
    if Ranges[Index].First > Next then
      Builder.Add(Next, Ranges[Index].First - 1);
    Next := Ranges[Index].Last + 1;
  end;
  if Next <= HighestCodePoint then
    Builder.Add(Next, HighestCodePoint);
  Result := Builder.Finish;
end;

function DifferenceOfRanges(const Left, Right: TUnicodeRanges): TUnicodeRanges;
begin
  Result := IntersectionOfRanges(Left, ComplementOfRanges(Right));
end;

function SingleRange(First, Last: LongWord): TUnicodeRanges;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].First := First;
  Result[0].Last := Last;
end;

end.
