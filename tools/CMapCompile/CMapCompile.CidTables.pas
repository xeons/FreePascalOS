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
  A character collection's CID to Unicode map from its cid2code.txt
  (cmap-resources): the table of every CID with the code each of the
  collection's CMaps gives it, a column a CMap.

  The text of a CID comes from the Unicode columns (UTF-32 ones, the
  collection's main one first, then the others, such as JIS2004's, then
  UCS-2 ones, which give the half-width forms theirs): the first that
  has a code for it. A column may list several codes (the CMap maps all
  of them to the CID; a "v" marks a vertical CMap's): the first is
  taken that is not a variant of another character (a no-break space or
  hyphen, a spacing or combining accent, a Kangxi radical, a
  compatibility ideograph, a vertical or compatibility form, private
  use), so that text searches find it; if all are, the first. This
  agrees with poppler-data's maps for over 97% of CIDs (Adobe-Japan1)
  to 99.9% (Adobe-GB1).

  The map is a CMap like poppler-data's Adobe-Japan1-UCS2: codes are
  CIDs of 2 bytes, and the CID each gives is the code point
  (Pdf.CMaps.CidToUnicodeMap).
}
unit CMapCompile.CidTables;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Pdf.CMapRanges,
  Pdf.CompactCMaps;

{ The map of the cid2code.txt at Path; False if it has no Unicode
  column. }
function ReadCidToUnicodeTable(const Path: string; out Contents: TCompactCMap): Boolean;
{ The map's name for the collection folder (Adobe-Japan1-7 gives
  Adobe-Japan1-UCS2). }
function CidToUnicodeMapName(const CollectionFolder: string): string;

implementation

function CidToUnicodeMapName(const CollectionFolder: string): string;
var
  Position: LongInt;
begin
  Result := CollectionFolder;
  Position := LastDelimiter('-', Result);
  if (Position > 0) and (Position < Length(Result)) and (Result[Position + 1] in ['0'..'9']) then
    SetLength(Result, Position - 1);
  Result := Result + '-UCS2';
end;

{ A code of a cell, -1 if unusable. }
function CodeValue(const Code: string): Int64;
var
  Text: string;
begin
  Text := Code;
  if (Text <> '') and (Text[Length(Text)] = 'v') then
    SetLength(Text, Length(Text) - 1);
  if not TryStrToInt64('$' + Text, Result) or (Result <= 0) or (Result > $10FFFF) or
     ((Result >= $D800) and (Result <= $DFFF)) then
    Result := -1;
end;

{ A variant of another character, taken only when a cell has nothing
  else. }
function IsVariantCharacter(CodePoint: Int64): Boolean;
begin
  Result := (CodePoint = $00A0) or (CodePoint = $2011) or
    ((CodePoint >= $02B0) and (CodePoint <= $036F)) or
    ((CodePoint >= $2E80) and (CodePoint <= $2FDF)) or
    ((CodePoint >= $E000) and (CodePoint <= $F8FF)) or
    ((CodePoint >= $F900) and (CodePoint <= $FAFF)) or
    ((CodePoint >= $FE10) and (CodePoint <= $FE1F)) or
    ((CodePoint >= $FE30) and (CodePoint <= $FE4F)) or
    ((CodePoint >= $2F800) and (CodePoint <= $2FA1F));
end;

{ The code point a cell gives, -1 for none ("*"). }
function CellCodePoint(const Cell: string): Int64;
var
  Codes: TStringArray;
  Index: LongInt;
  Value: Int64;
begin
  Result := -1;
  if (Cell = '') or (Cell = '*') then
    Exit;
  Codes := Cell.Split([',']);
  for Index := 0 to High(Codes) do
  begin
    Value := CodeValue(Codes[Index]);
    if Value < 0 then
      Continue;
    if not IsVariantCharacter(Value) then
      Exit(Value);
    if Result < 0 then
      Result := Value;
  end;
end;

{ The UTF-32 columns of the header in order (the collection's main one
  first), then the UCS-2 ones. }
function UnicodeColumns(const Header: TStringArray): specialize TArray<LongInt>;
var
  Index: LongInt;
  Pass: LongInt;
  Wanted: Boolean;
begin
  Result := nil;
  for Pass := 0 to 1 do
    for Index := 1 to High(Header) do
    begin
      if Pass = 0 then
        Wanted := Header[Index].EndsWith('-UTF32')
      else
        Wanted := Header[Index].EndsWith('-UCS2') or Header[Index].EndsWith('-UCS2-HW');
      if Wanted then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Index;
      end;
    end;
end;

procedure AddMapping(var Contents: TCompactCMap; var Count: LongInt; Cid: LongInt; CodePoint: LongInt);
begin
  if Count = Length(Contents.Cids) then
    SetLength(Contents.Cids, 2 * Count + 1024);
  Contents.Cids[Count].Low := CodeKey(Cid, 2);
  Contents.Cids[Count].High := CodeKey(Cid, 2);
  Contents.Cids[Count].Cid := CodePoint;
  Inc(Count);
end;

function ReadCidToUnicodeTable(const Path: string; out Contents: TCompactCMap): Boolean;
var
  Lines: TStringList;
  LineIndex: LongInt;
  Cells: TStringArray;
  Columns: specialize TArray<LongInt>;
  ColumnIndex: LongInt;
  Cid: LongInt;
  CodePoint: Int64;
  Count: LongInt;
begin
  ClearCompactCMap(Contents);
  Result := False;
  Count := 0;
  Columns := nil;
  SetLength(Contents.Codespaces, 1);
  FillChar(Contents.Codespaces[0], SizeOf(TCodespaceRange), 0);
  Contents.Codespaces[0].ByteCount := 2;
  Contents.Codespaces[0].High[0] := $FF;
  Contents.Codespaces[0].High[1] := $FF;
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    for LineIndex := 0 to Lines.Count - 1 do
    begin
      Cells := Lines[LineIndex].Split([#9]);
      if Length(Cells) = 0 then
        Continue;
      if Cells[0] = 'CID' then
      begin
        Columns := UnicodeColumns(Cells);
        Continue;
      end;
      if (Columns = nil) or not TryStrToInt(Cells[0], Cid) or (Cid < 0) or (Cid > $FFFF) then
        Continue;
      for ColumnIndex := 0 to High(Columns) do
      begin
        if Columns[ColumnIndex] > High(Cells) then
          Continue;
        CodePoint := CellCodePoint(Cells[Columns[ColumnIndex]]);
        if CodePoint > 0 then
        begin
          AddMapping(Contents, Count, Cid, CodePoint);
          Break;
        end;
      end;
    end;
  finally
    Lines.Free;
  end;
  SetLength(Contents.Cids, Count);
  Result := Columns <> nil;
end;

end.
