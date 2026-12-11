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
  MMR (ITU-T T.6, "Modified Modified READ") decoding as JBIG2 uses it
  (T.88, 6.2.6): every row coded two-dimensionally against the one above
  (the first against a white row), black = 1, no end-of-line codes, and
  perhaps an end-of-facsimile-block code (two EOLs) after the last row.

  Unlike the TIFF fax decoder (Image.Tiff.Ccitt, whose code tables this
  shares), it says how many bytes it used, since the gray-scale planes
  of a halftone region follow each other in one stream. Where the data
  breaks the rules or runs out, decoding stops and the rows left are 0.
}
unit Pdf.Jbig2.Mmr;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Pdf.Jbig2.Bitmaps;

{ Decodes Width x Height pixels from the Count bytes at Data; Used is
  how many bytes the bitmap took (an EOFB included, whole bytes). }
function DecodeMmrBitmap(Data: PByte; Count: SizeInt; Width, Height: LongInt; out Used: SizeInt): TJbig2Bitmap;

implementation

uses
  Image.Tiff.CcittCodes;

type
  TMmrReader = record
    Data: PByte;
    Count: SizeInt;
    Position: Int64;
  end;

  TChanges = record
    Positions: array of LongInt;
    Count: LongInt;
  end;

const
  EndOfBlock = $001001;

function PeekBits(constref Reader: TMmrReader; Bits: LongInt): LongWord;
var
  First, Index: Int64;
  Value: QWord;
  Step: LongInt;
begin
  First := Reader.Position shr 3;
  Value := 0;
  for Step := 0 to 4 do
  begin
    Index := First + Step;
    Value := Value shl 8;
    if Index < Reader.Count then
      Value := Value or Reader.Data[Index];
  end;
  Result := LongWord((Value shr (40 - (Reader.Position and 7) - Bits)) and ((QWord(1) shl Bits) - 1));
end;

function AtEnd(constref Reader: TMmrReader): Boolean; inline;
begin
  Result := Reader.Position >= Int64(Reader.Count) * 8;
end;

function ReadRun(var Reader: TMmrReader; Table: PCcittRunTable; Width: LongInt; out Run: LongInt): Boolean;
var
  Entry: TCcittRunEntry;
begin
  Run := 0;
  repeat
    if AtEnd(Reader) then
      Exit(False);
    Entry := Table^[PeekBits(Reader, CcittRunBits)];
    if Entry.Length = 0 then
      Exit(False);
    Inc(Reader.Position, Entry.Length);
    Inc(Run, Entry.Run);
    if Run > Width + 2560 then
      Exit(False);
  until Entry.Run < 64;
  Result := True;
end;

procedure AddChange(var Changes: TChanges; Position, Width: LongInt);
begin
  if Position > Width then
    Position := Width;
  if (Changes.Count > 0) and (Position < Changes.Positions[Changes.Count - 1]) then
    Position := Changes.Positions[Changes.Count - 1];
  if Changes.Count < Width + 1 then
  begin
    Changes.Positions[Changes.Count] := Position;
    Inc(Changes.Count);
  end;
end;

procedure EndChanges(var Changes: TChanges; Width: LongInt);
begin
  Changes.Positions[Changes.Count] := Width;
  Changes.Positions[Changes.Count + 1] := Width;
  Changes.Positions[Changes.Count + 2] := Width;
end;

const
  VerticalOffsets: array[CcittModeVertical0..CcittModeVerticalLeft3] of LongInt = (0, 1, 2, 3, -1, -2, -3);

{ One row against Reference; False where the data stops making sense. }
function DecodeRow(var Reader: TMmrReader; Width: LongInt; constref Reference: TChanges; var Changes: TChanges): Boolean;
var
  A0, A1, A2, B1, B2, Start, FirstRun, SecondRun, ReferenceIndex: LongInt;
  Black: Boolean;
  Entry: TCcittModeEntry;
  FirstTable, SecondTable: PCcittRunTable;
begin
  Changes.Count := 0;
  A0 := -1;
  Black := False;
  ReferenceIndex := 0;
  Result := False;
  while A0 < Width do
  begin
    while (ReferenceIndex > 0) and (Reference.Positions[ReferenceIndex - 1] > A0) do
      Dec(ReferenceIndex);
    while (ReferenceIndex < Reference.Count) and (Reference.Positions[ReferenceIndex] <= A0) do
      Inc(ReferenceIndex);
    if Odd(ReferenceIndex) <> Black then
      Inc(ReferenceIndex);
    B1 := Reference.Positions[ReferenceIndex];
    B2 := Reference.Positions[ReferenceIndex + 1];
    if AtEnd(Reader) then
      Break;
    Entry := ModeTable^[PeekBits(Reader, CcittModeBits)];
    if Entry.Length = 0 then
      Break;
    Inc(Reader.Position, Entry.Length);
    case Entry.Mode of
      CcittModePass:
        A0 := B2;
      CcittModeHorizontal:
        begin
          Start := A0;
          if Start < 0 then
            Start := 0;
          if Black then
          begin
            FirstTable := BlackRunTable;
            SecondTable := WhiteRunTable;
          end
          else
          begin
            FirstTable := WhiteRunTable;
            SecondTable := BlackRunTable;
          end;
          if not ReadRun(Reader, FirstTable, Width, FirstRun) or not ReadRun(Reader, SecondTable, Width, SecondRun) then
            Break;
          A1 := Start + FirstRun;
          if A1 > Width then
            A1 := Width;
          A2 := A1 + SecondRun;
          if A2 > Width then
            A2 := Width;
          AddChange(Changes, A1, Width);
          AddChange(Changes, A2, Width);
          A0 := A2;
        end;
      CcittModeVertical0..CcittModeVerticalLeft3:
        begin
          A1 := B1 + VerticalOffsets[Entry.Mode];
          if (A1 < A0) or (A1 < 0) or (A1 > Width) then
            Break;
          AddChange(Changes, A1, Width);
          A0 := A1;
          Black := not Black;
        end;
    else
      Break;
    end;
  end;
  if A0 >= Width then
    Result := True;
  EndChanges(Changes, Width);
end;

procedure WriteRow(constref Changes: TChanges; var Bitmap: TJbig2Bitmap; Y: LongInt);
var
  Index, Position, Last: LongInt;
  Row: PByte;
begin
  Row := RowAt(Bitmap, Y);
  Index := 0;
  while Index + 1 <= Changes.Count do
  begin
    Position := Changes.Positions[Index];
    if Index + 1 < Changes.Count then
      Last := Changes.Positions[Index + 1]
    else
      Last := Bitmap.Width;
    while Position < Last do
    begin
      if ((Position and 7) = 0) and (Position + 8 <= Last) then
      begin
        Row[Position shr 3] := $FF;
        Inc(Position, 8);
      end
      else
      begin
        Row[Position shr 3] := Row[Position shr 3] or ($80 shr (Position and 7));
        Inc(Position);
      end;
    end;
    Inc(Index, 2);
  end;
end;

function DecodeMmrBitmap(Data: PByte; Count: SizeInt; Width, Height: LongInt; out Used: SizeInt): TJbig2Bitmap;
var
  Reader: TMmrReader;
  Reference, Current, Swap: TChanges;
  Row: LongInt;
  Ended: Boolean;
begin
  Result := NewBitmap(Width, Height);
  Reader.Data := Data;
  Reader.Count := Count;
  Reader.Position := 0;
  Reference := Default(TChanges);
  Current := Default(TChanges);
  SetLength(Reference.Positions, Width + 4);
  SetLength(Current.Positions, Width + 4);
  EndChanges(Reference, Width);
  Ended := False;
  Row := 0;
  while (Row < Height) and not Ended do
  begin
    if PeekBits(Reader, 24) = EndOfBlock then
    begin
      Inc(Reader.Position, 24);
      Ended := True;
      Break;
    end;
    if AtEnd(Reader) then
      Break;
    if not DecodeRow(Reader, Width, Reference, Current) then
      Ended := True;
    WriteRow(Current, Result, Row);
    Swap := Reference;
    Reference := Current;
    Current := Swap;
    Inc(Row);
  end;
  if not Ended and (PeekBits(Reader, 24) = EndOfBlock) then
    Inc(Reader.Position, 24);
  Used := (Reader.Position + 7) shr 3;
  if Used > Count then
    Used := Count;
end;

end.
