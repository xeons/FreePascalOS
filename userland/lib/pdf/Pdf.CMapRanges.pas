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
  The mappings of a CMap (Pdf.CMaps) as sorted ranges of codes.

  A code is keyed with its length: the byte count above the code's
  32 bits, so <41> and <0041> are different codes and all the codes of
  one length lie together. A range maps each of its codes to Value plus
  the code's distance from Origin (Origin is the first code of the
  range as the CMap gave it; a range cut into pieces keeps it).

  Ranges are added in the order the CMap defines them; when a CMap
  defines a code twice, the later definition wins. FinishRanges sorts
  them and, if any overlap, cuts them so that none do (a sweep over
  their ends with a heap of the ranges covering the current code, the
  latest on top), so that FindRange is a plain binary search.
}
unit Pdf.CMapRanges;

{$mode objfpc}
{$H+}

interface

type
  { A codespace range: codes of ByteCount bytes (1-4), each byte between
    its Low and High. }
  TCodespaceRange = record
    ByteCount: LongInt;
    Low: array[0..3] of Byte;
    High: array[0..3] of Byte;
  end;

  TCMapRange = record
    Low: QWord;
    High: QWord;
    Origin: QWord;
    Value: LongInt;
    { The definition's place in the CMap: later ones win. }
    Order: LongInt;
  end;

  TCMapRangeList = record
    Items: array of TCMapRange;
    Count: LongInt;
  end;

{ The key of a code of ByteCount bytes (1-4). }
function CodeKey(Code: LongWord; ByteCount: LongInt): QWord; inline;
procedure ClearRanges(out List: TCMapRangeList);
{ Low and High are keys of the same length, Low <= High. }
procedure AddRange(var List: TCMapRangeList; Low, High: QWord; Value: LongInt);
{ Sorts the ranges and cuts overlapping ones apart. }
procedure FinishRanges(var List: TCMapRangeList);
{ The range holding Key (after FinishRanges); False if none. }
function FindRange(const List: TCMapRangeList; Key: QWord; out Index: LongInt): Boolean;
{ What the range at Index maps Key to (Value plus Key's offset). }
function RangeValue(const List: TCMapRangeList; Index: LongInt; Key: QWord): Int64;

implementation

function CodeKey(Code: LongWord; ByteCount: LongInt): QWord;
begin
  Result := (QWord(ByteCount) shl 32) or Code;
end;

procedure ClearRanges(out List: TCMapRangeList);
begin
  List.Items := nil;
  List.Count := 0;
end;

procedure AddRange(var List: TCMapRangeList; Low, High: QWord; Value: LongInt);
begin
  if High < Low then
    Exit;
  if List.Count = Length(List.Items) then
    SetLength(List.Items, 2 * List.Count + 64);
  List.Items[List.Count].Low := Low;
  List.Items[List.Count].High := High;
  List.Items[List.Count].Origin := Low;
  List.Items[List.Count].Value := Value;
  List.Items[List.Count].Order := List.Count;
  Inc(List.Count);
end;

function ComesBefore(const First, Second: TCMapRange): Boolean; inline;
begin
  Result := (First.Low < Second.Low) or ((First.Low = Second.Low) and (First.Order < Second.Order));
end;

{ A bottom-up merge sort by Low, then Order (n log n whatever the input). }
procedure SortRanges(var List: TCMapRangeList);
var
  Spare: array of TCMapRange;
  Width: LongInt;
  Start: LongInt;
  Middle: LongInt;
  Finish: LongInt;
  Left: LongInt;
  Right: LongInt;
  Target: LongInt;
begin
  if List.Count < 2 then
    Exit;
  SetLength(Spare, List.Count);
  Width := 1;
  while Width < List.Count do
  begin
    Start := 0;
    while Start < List.Count do
    begin
      Middle := Start + Width;
      if Middle > List.Count then
        Middle := List.Count;
      Finish := Start + 2 * Width;
      if Finish > List.Count then
        Finish := List.Count;
      Left := Start;
      Right := Middle;
      Target := Start;
      while Target < Finish do
      begin
        if (Left < Middle) and ((Right >= Finish) or not ComesBefore(List.Items[Right], List.Items[Left])) then
        begin
          Spare[Target] := List.Items[Left];
          Inc(Left);
        end
        else
        begin
          Spare[Target] := List.Items[Right];
          Inc(Right);
        end;
        Inc(Target);
      end;
      Start := Finish;
    end;
    Move(Spare[0], List.Items[0], List.Count * SizeOf(TCMapRange));
    Width := Width * 2;
  end;
end;

function HasOverlaps(const List: TCMapRangeList): Boolean;
var
  Index: LongInt;
  Reach: QWord;
begin
  Result := False;
  if List.Count = 0 then
    Exit;
  Reach := List.Items[0].High;
  for Index := 1 to List.Count - 1 do
  begin
    if List.Items[Index].Low <= Reach then
      Exit(True);
    Reach := List.Items[Index].High;
  end;
end;

type
  { A max-heap of range indices by Order. }
  TRangeHeap = record
    Items: array of LongInt;
    Count: LongInt;
  end;

procedure PushRange(var Heap: TRangeHeap; const Ranges: array of TCMapRange; Index: LongInt);
var
  Position: LongInt;
  Parent: LongInt;
  Swap: LongInt;
begin
  if Heap.Count = Length(Heap.Items) then
    SetLength(Heap.Items, 2 * Heap.Count + 16);
  Position := Heap.Count;
  Heap.Items[Position] := Index;
  Inc(Heap.Count);
  while Position > 0 do
  begin
    Parent := (Position - 1) div 2;
    if Ranges[Heap.Items[Parent]].Order >= Ranges[Heap.Items[Position]].Order then
      Break;
    Swap := Heap.Items[Parent];
    Heap.Items[Parent] := Heap.Items[Position];
    Heap.Items[Position] := Swap;
    Position := Parent;
  end;
end;

procedure PopRange(var Heap: TRangeHeap; const Ranges: array of TCMapRange);
var
  Position: LongInt;
  Child: LongInt;
  Swap: LongInt;
begin
  Dec(Heap.Count);
  if Heap.Count = 0 then
    Exit;
  Heap.Items[0] := Heap.Items[Heap.Count];
  Position := 0;
  while True do
  begin
    Child := 2 * Position + 1;
    if Child >= Heap.Count then
      Break;
    if (Child + 1 < Heap.Count) and (Ranges[Heap.Items[Child + 1]].Order > Ranges[Heap.Items[Child]].Order) then
      Inc(Child);
    if Ranges[Heap.Items[Position]].Order >= Ranges[Heap.Items[Child]].Order then
      Break;
    Swap := Heap.Items[Child];
    Heap.Items[Child] := Heap.Items[Position];
    Heap.Items[Position] := Swap;
    Position := Child;
  end;
end;

procedure EmitPiece(var Pieces: TCMapRangeList; const Source: TCMapRange; Low, High: QWord);
var
  Last: LongInt;
begin
  Last := Pieces.Count - 1;
  if (Last >= 0) and (Pieces.Items[Last].Order = Source.Order) and (Pieces.Items[Last].High + 1 = Low) then
  begin
    Pieces.Items[Last].High := High;
    Exit;
  end;
  if Pieces.Count = Length(Pieces.Items) then
    SetLength(Pieces.Items, 2 * Pieces.Count + 64);
  Pieces.Items[Pieces.Count] := Source;
  Pieces.Items[Pieces.Count].Low := Low;
  Pieces.Items[Pieces.Count].High := High;
  Inc(Pieces.Count);
end;

{ Ranges sorted by Low into pieces that do not overlap, each code given
  to the latest range holding it. }
procedure CutOverlaps(var List: TCMapRangeList);
var
  Heap: TRangeHeap;
  Pieces: TCMapRangeList;
  Next: LongInt;
  Position: QWord;
  Change: QWord;
  Top: LongInt;
begin
  Heap.Items := nil;
  Heap.Count := 0;
  ClearRanges(Pieces);
  Next := 0;
  Position := 0;
  while (Next < List.Count) or (Heap.Count > 0) do
  begin
    if Heap.Count = 0 then
      Position := List.Items[Next].Low;
    while (Next < List.Count) and (List.Items[Next].Low <= Position) do
    begin
      PushRange(Heap, List.Items[0..List.Count - 1], Next);
      Inc(Next);
    end;
    while (Heap.Count > 0) and (List.Items[Heap.Items[0]].High < Position) do
      PopRange(Heap, List.Items[0..List.Count - 1]);
    if Heap.Count = 0 then
      Continue;
    Top := Heap.Items[0];
    Change := List.Items[Top].High + 1;
    if (Next < List.Count) and (List.Items[Next].Low < Change) then
      Change := List.Items[Next].Low;
    EmitPiece(Pieces, List.Items[Top], Position, Change - 1);
    Position := Change;
  end;
  List := Pieces;
end;

procedure FinishRanges(var List: TCMapRangeList);
begin
  SortRanges(List);
  if HasOverlaps(List) then
    CutOverlaps(List);
  SetLength(List.Items, List.Count);
end;

function FindRange(const List: TCMapRangeList; Key: QWord; out Index: LongInt): Boolean;
var
  Lowest: LongInt;
  Highest: LongInt;
  Middle: LongInt;
begin
  Index := -1;
  Lowest := 0;
  Highest := List.Count - 1;
  { The last range starting at or before Key. }
  while Lowest <= Highest do
  begin
    Middle := Lowest + (Highest - Lowest) div 2;
    if List.Items[Middle].Low <= Key then
    begin
      Index := Middle;
      Lowest := Middle + 1;
    end
    else
      Highest := Middle - 1;
  end;
  Result := (Index >= 0) and (List.Items[Index].High >= Key);
end;

function RangeValue(const List: TCMapRangeList; Index: LongInt; Key: QWord): Int64;
begin
  Result := Int64(List.Items[Index].Value) + Int64(Key - List.Items[Index].Origin);
end;

end.
