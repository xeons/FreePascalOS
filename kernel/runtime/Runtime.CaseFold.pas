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
  Case folding of UTF-8 text as ext4 case-insensitive folders do it
  (Unicode 12.1; Runtime.CaseFoldData has the tables): each character is
  replaced by its full case folding and canonical decomposition until
  nothing changes (Hangul syllables are decomposed by their formula),
  default ignorable code points are dropped, and runs of combining marks
  are put in canonical order (a stable sort by combining class). Two
  names are the same name in such a folder when their foldings are equal.
}
unit Runtime.CaseFold;

{$mode objfpc}
{$pointermath on}

interface

const
  { Room enough for the folding of any 255-byte name. }
  MaximumFoldedLength = 1024;

{ Folds Source (Length bytes of UTF-8) into Destination (Capacity bytes),
  setting FoldedLength. False if Source is not valid UTF-8 or the result
  does not fit. }
function FoldUtf8(Source: PByte; Length: LongWord; Destination: PByte; Capacity: LongWord;
  out FoldedLength: LongWord): Boolean;

implementation

uses
  Runtime.CaseFoldData;

const
  MaximumFoldedCodePoints = 512;
  HangulFirst = $AC00;
  HangulLast = $D7A3;
  HangulLeadFirst = $1100;
  HangulVowelFirst = $1161;
  HangulTrailFirst = $11A7;
  HangulVowelCount = 21;
  HangulTrailCount = 28;

type
  TCodePoints = record
    Items: array[0..MaximumFoldedCodePoints - 1] of LongWord;
    Count: LongWord;
  end;

{ Decodes the code point at Source[Position], advancing Position; False
  for anything that is not well formed UTF-8 (overlong forms, surrogates
  and code points past U+10FFFF included). }
function DecodeNext(Source: PByte; Length: LongWord; var Position: LongWord; out Code: LongWord): Boolean;
var
  Lead: Byte;
  Extra, Index: LongWord;
  Minimum: LongWord;
begin
  Result := False;
  Lead := Source[Position];
  if Lead < $80 then
  begin
    Code := Lead;
    Inc(Position);
    Exit(True);
  end;
  if (Lead and $E0) = $C0 then
  begin
    Code := Lead and $1F;
    Extra := 1;
    Minimum := $80;
  end
  else if (Lead and $F0) = $E0 then
  begin
    Code := Lead and $0F;
    Extra := 2;
    Minimum := $800;
  end
  else if (Lead and $F8) = $F0 then
  begin
    Code := Lead and $07;
    Extra := 3;
    Minimum := $10000;
  end
  else
    Exit;
  if Position + Extra >= Length then
    Exit;
  for Index := 1 to Extra do
  begin
    if (Source[Position + Index] and $C0) <> $80 then
      Exit;
    Code := (Code shl 6) or (Source[Position + Index] and $3F);
  end;
  if (Code < Minimum) or (Code > $10FFFF) or ((Code >= $D800) and (Code <= $DFFF)) then
    Exit;
  Position := Position + Extra + 1;
  Result := True;
end;

function InRanges(const Ranges: array of TCodeRange; Code: LongWord; out Value: Byte): Boolean;
var
  Lower, Upper, Middle: LongWord;
begin
  Value := 0;
  Lower := 0;
  Upper := Length(Ranges);
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if Code < Ranges[Middle].First then
      Upper := Middle
    else if Code > Ranges[Middle].Last then
      Lower := Middle + 1
    else
    begin
      Value := Ranges[Middle].Value;
      Exit(True);
    end;
  end;
  Result := False;
end;

function CombiningClassOf(Code: LongWord): Byte;
begin
  InRanges(CombiningClassRanges, Code, Result);
end;

function FindMapping(Code: LongWord; out Mapping: TFoldMapping): Boolean;
var
  Lower, Upper, Middle: LongWord;
begin
  Lower := 0;
  Upper := Length(FoldMappings);
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if Code < FoldMappings[Middle].CodePoint then
      Upper := Middle
    else if Code > FoldMappings[Middle].CodePoint then
      Lower := Middle + 1
    else
    begin
      Mapping := FoldMappings[Middle];
      Exit(True);
    end;
  end;
  Result := False;
end;

function Append(var Points: TCodePoints; Code: LongWord): Boolean;
begin
  Result := Points.Count < MaximumFoldedCodePoints;
  if Result then
  begin
    Points.Items[Points.Count] := Code;
    Inc(Points.Count);
  end;
end;

{ Appends what Code folds to (the tables hold the finished result). }
function AppendFolded(var Points: TCodePoints; Code: LongWord): Boolean;
var
  Mapping: TFoldMapping;
  Index: LongWord;
  Syllable: LongWord;
  Ignored: Byte;
begin
  if InRanges(IgnorableRanges, Code, Ignored) then
    Exit(True);
  if (Code >= HangulFirst) and (Code <= HangulLast) then
  begin
    Syllable := Code - HangulFirst;
    Result := Append(Points, HangulLeadFirst + Syllable div (HangulVowelCount * HangulTrailCount)) and
      Append(Points, HangulVowelFirst + (Syllable mod (HangulVowelCount * HangulTrailCount)) div HangulTrailCount);
    if Result and (Syllable mod HangulTrailCount <> 0) then
      Result := Append(Points, HangulTrailFirst + Syllable mod HangulTrailCount);
    Exit;
  end;
  if not FindMapping(Code, Mapping) then
    Exit(Append(Points, Code));
  Result := True;
  for Index := 1 to Mapping.Count do
    if Result then
      Result := Append(Points, FoldSequence[Mapping.First + Index - 1]);
end;

{ Puts each run of combining marks in canonical order (a stable
  insertion sort by combining class). }
procedure OrderCombiningMarks(var Points: TCodePoints);
var
  Index: Integer;
  Back: LongWord;
  Code: LongWord;
  CodeClass: Byte;
begin
  for Index := 1 to Points.Count - 1 do
  begin
    Code := Points.Items[Index];
    CodeClass := CombiningClassOf(Code);
    if CodeClass = 0 then
      Continue;
    Back := Index;
    while (Back > 0) and (CombiningClassOf(Points.Items[Back - 1]) > CodeClass) do
    begin
      Points.Items[Back] := Points.Items[Back - 1];
      Dec(Back);
    end;
    Points.Items[Back] := Code;
  end;
end;

function Encode(Code: LongWord; Destination: PByte; Capacity: LongWord; var Position: LongWord): Boolean;
var
  Size: LongWord;
begin
  if Code < $80 then
    Size := 1
  else if Code < $800 then
    Size := 2
  else if Code < $10000 then
    Size := 3
  else
    Size := 4;
  if Position + Size > Capacity then
    Exit(False);
  case Size of
    1: Destination[Position] := Byte(Code);
    2:
      begin
        Destination[Position] := Byte($C0 or (Code shr 6));
        Destination[Position + 1] := Byte($80 or (Code and $3F));
      end;
    3:
      begin
        Destination[Position] := Byte($E0 or (Code shr 12));
        Destination[Position + 1] := Byte($80 or ((Code shr 6) and $3F));
        Destination[Position + 2] := Byte($80 or (Code and $3F));
      end;
  else
    Destination[Position] := Byte($F0 or (Code shr 18));
    Destination[Position + 1] := Byte($80 or ((Code shr 12) and $3F));
    Destination[Position + 2] := Byte($80 or ((Code shr 6) and $3F));
    Destination[Position + 3] := Byte($80 or (Code and $3F));
  end;
  Position := Position + Size;
  Result := True;
end;

function FoldUtf8(Source: PByte; Length: LongWord; Destination: PByte; Capacity: LongWord;
  out FoldedLength: LongWord): Boolean;
var
  Points: TCodePoints;
  Position: LongWord;
  Code: LongWord;
  Index: LongWord;
begin
  FoldedLength := 0;
  Points.Count := 0;
  Position := 0;
  while Position < Length do
  begin
    if not DecodeNext(Source, Length, Position, Code) or not AppendFolded(Points, Code) then
      Exit(False);
  end;
  if Points.Count > 1 then
    OrderCombiningMarks(Points);
  Position := 0;
  for Index := 1 to Points.Count do
    if not Encode(Points.Items[Index - 1], Destination, Capacity, Position) then
      Exit(False);
  FoldedLength := Position;
  Result := True;
end;

end.
