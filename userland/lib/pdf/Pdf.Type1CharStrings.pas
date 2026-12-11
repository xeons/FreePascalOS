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
  Type 1 charstrings (Adobe Type 1 Font Format, chapter 6), already
  decrypted, run into outlines (Font.Outlines) of lines and cubic
  curves in character space.

  hsbw and sbw set the side bearing point the outline starts from and
  the advance; then moves (rmoveto, hmoveto, vmoveto), lines (rlineto,
  hlineto, vlineto), curves (rrcurveto, vhcurveto, hvcurveto) and
  closepath draw it; callsubr and return run subroutines; hints (stems,
  dotsection) are skipped, the system hinting its own way. div divides
  (its operands may be large numbers).

  callothersubr calls the font's PostScript OtherSubrs, here done
  natively: 0 to 2 are flex (1 starts it, so moves only collect
  points; 2 adds the current point; 0 ends it, drawing two curves
  through the seven points collected and leaving the end point for
  pop pop setcurrentpoint), 3 is hint replacement (leaving 3, so the
  subroutine called next is the no-op Subrs 3). Others give their
  arguments back to pop unchanged. seac builds an accented glyph from
  two others named by StandardEncoding codes: the base at the origin,
  the accent moved by (adx - asb, ady) as FreeType's Type 1 decoder
  places it (FreeType is GPL-2.0-or-later), the advance its own.

  Every read is checked; nesting deeper than ten subroutines, more
  than 65536 operators, a stack overflow, an unknown subroutine or
  glyph refuses the glyph (it is drawn as nothing).
}
unit Pdf.Type1CharStrings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.Outlines;

type
  TByteStrings = array of TBytes;

  TType1CharStringContext = record
    { Decrypted, the lenIV bytes dropped. }
    Subroutines: TByteStrings;
    CharStrings: TByteStrings;
    { The glyph StandardEncoding gives each code (seac), -1 for none;
      empty for no seac. }
    StandardCodeGlyphs: array of LongInt;
  end;

{ Glyph's outline and advance (character space); False if its program
  is broken. }
function RunType1CharString(const Context: TType1CharStringContext; Glyph: LongInt; out Outline: TGlyphOutline;
  out Advance: Double): Boolean;

implementation

const
  MaximumStack = 64;
  MaximumDepth = 10;
  MaximumOperations = 65536;
  FlexPointCount = 7;
  Farthest = 1000000;

type
  TType1Machine = record
    Stack: array[0..MaximumStack - 1] of Double;
    Count: LongInt;
    { What callothersubr leaves for pop, the next on top. }
    Results: array[0..MaximumStack - 1] of Double;
    ResultCount: LongInt;
    X: Double;
    Y: Double;
    OriginX: Double;
    OriginY: Double;
    Advance: Double;
    ContourOpen: Boolean;
    Finished: Boolean;
    Failed: Boolean;
    InAccent: Boolean;
    Operations: LongInt;
    Flexing: Boolean;
    FlexCount: LongInt;
    FlexX: array[0..FlexPointCount - 1] of Double;
    FlexY: array[0..FlexPointCount - 1] of Double;
  end;
  PType1Machine = ^TType1Machine;

procedure CloseContour(var Machine: TType1Machine; var Outline: TGlyphOutline);
begin
  if not Machine.ContourOpen then
    Exit;
  Machine.ContourOpen := False;
  CloseOutlineContour(Outline);
end;

procedure EnsureContour(var Machine: TType1Machine; var Outline: TGlyphOutline);
begin
  if Machine.ContourOpen then
    Exit;
  AddOutlinePoint(Outline, Machine.X, Machine.Y, True);
  Machine.ContourOpen := True;
end;

procedure MoveTo(var Machine: TType1Machine; var Outline: TGlyphOutline; DeltaX, DeltaY: Double);
begin
  Machine.X := Machine.X + DeltaX;
  Machine.Y := Machine.Y + DeltaY;
  { Inside flex a move only moves the pen (othersubr 2 takes the
    points). }
  if Machine.Flexing then
    Exit;
  CloseContour(Machine, Outline);
  AddOutlinePoint(Outline, Machine.X, Machine.Y, True);
  Machine.ContourOpen := True;
end;

procedure LineTo(var Machine: TType1Machine; var Outline: TGlyphOutline; DeltaX, DeltaY: Double);
begin
  EnsureContour(Machine, Outline);
  Machine.X := Machine.X + DeltaX;
  Machine.Y := Machine.Y + DeltaY;
  AddOutlinePoint(Outline, Machine.X, Machine.Y, True);
end;

procedure CurveTo(var Machine: TType1Machine; var Outline: TGlyphOutline;
  DeltaX1, DeltaY1, DeltaX2, DeltaY2, DeltaX3, DeltaY3: Double);
begin
  EnsureContour(Machine, Outline);
  Machine.X := Machine.X + DeltaX1;
  Machine.Y := Machine.Y + DeltaY1;
  AddCubicControlPoint(Outline, Machine.X, Machine.Y);
  Machine.X := Machine.X + DeltaX2;
  Machine.Y := Machine.Y + DeltaY2;
  AddCubicControlPoint(Outline, Machine.X, Machine.Y);
  Machine.X := Machine.X + DeltaX3;
  Machine.Y := Machine.Y + DeltaY3;
  AddOutlinePoint(Outline, Machine.X, Machine.Y, True);
end;

procedure Push(var Machine: TType1Machine; Value: Double);
begin
  if Machine.Count >= MaximumStack then
  begin
    Machine.Failed := True;
    Exit;
  end;
  Machine.Stack[Machine.Count] := Value;
  Inc(Machine.Count);
end;

function Pop(var Machine: TType1Machine): Double;
begin
  if Machine.Count <= 0 then
  begin
    Machine.Failed := True;
    Exit(0);
  end;
  Dec(Machine.Count);
  Result := Machine.Stack[Machine.Count];
end;

{ Whether the operator has its Count arguments; refuses the glyph if not. }
function HasArguments(var Machine: TType1Machine; Count: LongInt): Boolean;
begin
  Result := Machine.Count >= Count;
  if not Result then
    Machine.Failed := True;
end;

function SafeRound(Value: Double): LongInt;
begin
  if not (Abs(Value) <= 1E9) then
    Result := -1
  else
    Result := Round(Value);
end;

{ othersubr 0: the two curves of a flex through the points collected
  (the first is the reference point, not drawn). }
procedure EndFlex(var Machine: TType1Machine; var Outline: TGlyphOutline; EndX, EndY: Double);
var
  Index: LongInt;
begin
  if not Machine.Flexing or (Machine.FlexCount <> FlexPointCount) then
  begin
    Machine.Failed := True;
    Exit;
  end;
  Machine.Flexing := False;
  for Index := 1 to FlexPointCount - 1 do
    if Index in [3, 6] then
      AddOutlinePoint(Outline, Machine.FlexX[Index], Machine.FlexY[Index], True)
    else
      AddCubicControlPoint(Outline, Machine.FlexX[Index], Machine.FlexY[Index]);
  Machine.X := Machine.FlexX[FlexPointCount - 1];
  Machine.Y := Machine.FlexY[FlexPointCount - 1];
  { pop pop setcurrentpoint: x comes off first. }
  Machine.Results[0] := EndY;
  Machine.Results[1] := EndX;
  Machine.ResultCount := 2;
end;

procedure CallOtherSubroutine(var Machine: TType1Machine; var Outline: TGlyphOutline);
var
  Number: LongInt;
  Count: LongInt;
  Index: LongInt;
  Arguments: array[0..MaximumStack - 1] of Double;
begin
  Number := SafeRound(Pop(Machine));
  Count := SafeRound(Pop(Machine));
  if Machine.Failed or (Count < 0) or (Count > Machine.Count) then
  begin
    Machine.Failed := True;
    Exit;
  end;
  for Index := Count - 1 downto 0 do
    Arguments[Index] := Pop(Machine);
  Machine.ResultCount := 0;
  case Number of
    0:
      if Count >= 3 then
        EndFlex(Machine, Outline, Arguments[Count - 2], Arguments[Count - 1])
      else
        Machine.Failed := True;
    1:
      begin
        EnsureContour(Machine, Outline);
        Machine.Flexing := True;
        Machine.FlexCount := 0;
      end;
    2:
      begin
        if not Machine.Flexing then
        begin
          Machine.Failed := True;
          Exit;
        end;
        if Machine.FlexCount < FlexPointCount then
        begin
          Machine.FlexX[Machine.FlexCount] := Machine.X;
          Machine.FlexY[Machine.FlexCount] := Machine.Y;
        end;
        Inc(Machine.FlexCount);
      end;
    3:
      begin
        Machine.Results[0] := 3;
        Machine.ResultCount := 1;
      end;
  else
    begin
      { Unknown: pop gives the arguments back in their order. }
      for Index := 0 to Count - 1 do
        Machine.Results[Index] := Arguments[Count - 1 - Index];
      Machine.ResultCount := Count;
    end;
  end;
end;

function ReadNumber(const CharString: TBytes; var Position: LongInt; First: Byte; out Value: Double): Boolean;
begin
  Result := False;
  Value := 0;
  case First of
    32..246:
      Value := LongInt(First) - 139;
    247..250:
      begin
        if Position >= Length(CharString) then
          Exit;
        Value := (LongInt(First) - 247) * 256 + LongInt(CharString[Position]) + 108;
        Inc(Position);
      end;
    251..254:
      begin
        if Position >= Length(CharString) then
          Exit;
        Value := -(LongInt(First) - 251) * 256 - LongInt(CharString[Position]) - 108;
        Inc(Position);
      end;
    255:
      begin
        if Position + 4 > Length(CharString) then
          Exit;
        Value := LongInt((LongWord(CharString[Position]) shl 24) or (LongWord(CharString[Position + 1]) shl 16) or
          (LongWord(CharString[Position + 2]) shl 8) or CharString[Position + 3]);
        Inc(Position, 4);
      end;
  else
    Exit;
  end;
  Result := True;
end;

procedure Run(var Machine: TType1Machine; const Context: TType1CharStringContext; const CharString: TBytes;
  Depth: LongInt; var Outline: TGlyphOutline); forward;

{ A part of an accented glyph: the glyph StandardEncoding gives Code,
  drawn from (OriginX, OriginY). }
procedure RunAccentPart(var Machine: TType1Machine; const Context: TType1CharStringContext; Code: LongInt;
  OriginX, OriginY: Double; var Outline: TGlyphOutline);
var
  Part: PType1Machine;
  Glyph: LongInt;
begin
  Glyph := -1;
  if (Code >= 0) and (Code <= 255) and (Length(Context.StandardCodeGlyphs) = 256) then
    Glyph := Context.StandardCodeGlyphs[Code];
  if (Glyph < 0) or (Glyph >= Length(Context.CharStrings)) then
  begin
    Machine.Failed := True;
    Exit;
  end;
  New(Part);
  try
    FillChar(Part^, SizeOf(Part^), 0);
    Part^.OriginX := OriginX;
    Part^.OriginY := OriginY;
    Part^.X := OriginX;
    Part^.Y := OriginY;
    Part^.InAccent := True;
    Part^.Operations := Machine.Operations;
    Run(Part^, Context, Context.CharStrings[Glyph], 0, Outline);
    CloseContour(Part^, Outline);
    Machine.Operations := Part^.Operations;
    if Part^.Failed then
      Machine.Failed := True;
  finally
    Dispose(Part);
  end;
end;

procedure DoAccentedGlyph(var Machine: TType1Machine; const Context: TType1CharStringContext;
  var Outline: TGlyphOutline);
var
  AccentSideBearing: Double;
  OffsetX: Double;
  OffsetY: Double;
  BaseCode: LongInt;
  AccentCode: LongInt;
begin
  if Machine.InAccent or not HasArguments(Machine, 5) then
  begin
    Machine.Failed := True;
    Exit;
  end;
  AccentSideBearing := Machine.Stack[0];
  OffsetX := Machine.Stack[1];
  OffsetY := Machine.Stack[2];
  BaseCode := SafeRound(Machine.Stack[3]);
  AccentCode := SafeRound(Machine.Stack[4]);
  Machine.Count := 0;
  CloseContour(Machine, Outline);
  RunAccentPart(Machine, Context, BaseCode, Machine.OriginX, Machine.OriginY, Outline);
  if not Machine.Failed then
    RunAccentPart(Machine, Context, AccentCode, Machine.OriginX + OffsetX - AccentSideBearing,
      Machine.OriginY + OffsetY, Outline);
  Machine.Finished := True;
end;

procedure DoEscape(var Machine: TType1Machine; const Context: TType1CharStringContext; Code: Byte;
  var Outline: TGlyphOutline);
var
  Divisor: Double;
  Dividend: Double;
begin
  case Code of
    0, 1, 2: { dotsection, vstem3, hstem3 }
      Machine.Count := 0;
    6: { seac }
      DoAccentedGlyph(Machine, Context, Outline);
    7: { sbw }
      if HasArguments(Machine, 4) then
      begin
        Machine.X := Machine.OriginX + Machine.Stack[0];
        Machine.Y := Machine.OriginY + Machine.Stack[1];
        Machine.Advance := Machine.Stack[2];
        Machine.Count := 0;
      end;
    12: { div }
      begin
        Divisor := Pop(Machine);
        Dividend := Pop(Machine);
        if Divisor = 0 then
          Push(Machine, 0)
        else
          Push(Machine, Dividend / Divisor);
      end;
    16: { callothersubr }
      CallOtherSubroutine(Machine, Outline);
    17: { pop }
      begin
        if Machine.ResultCount <= 0 then
        begin
          Machine.Failed := True;
          Exit;
        end;
        Dec(Machine.ResultCount);
        Push(Machine, Machine.Results[Machine.ResultCount]);
      end;
    33: { setcurrentpoint }
      if HasArguments(Machine, 2) then
      begin
        Machine.X := Machine.OriginX + Machine.Stack[Machine.Count - 2];
        Machine.Y := Machine.OriginY + Machine.Stack[Machine.Count - 1];
        Machine.Count := 0;
      end;
  else
    Machine.Count := 0;
  end;
end;

procedure Run(var Machine: TType1Machine; const Context: TType1CharStringContext; const CharString: TBytes;
  Depth: LongInt; var Outline: TGlyphOutline);
var
  Position: LongInt;
  First: Byte;
  Value: Double;
  Number: LongInt;
begin
  if Depth > MaximumDepth then
  begin
    Machine.Failed := True;
    Exit;
  end;
  Position := 0;
  while not Machine.Finished and not Machine.Failed and (Position < Length(CharString)) do
  begin
    Inc(Machine.Operations);
    if Machine.Operations > MaximumOperations then
    begin
      Machine.Failed := True;
      Exit;
    end;
    First := CharString[Position];
    Inc(Position);
    if First >= 32 then
    begin
      if not ReadNumber(CharString, Position, First, Value) then
      begin
        Machine.Failed := True;
        Exit;
      end;
      Push(Machine, Value);
      Continue;
    end;
    case First of
      1, 3: { hstem, vstem }
        Machine.Count := 0;
      4: { vmoveto }
        if HasArguments(Machine, 1) then
          MoveTo(Machine, Outline, 0, Machine.Stack[0]);
      5: { rlineto }
        if HasArguments(Machine, 2) then
          LineTo(Machine, Outline, Machine.Stack[0], Machine.Stack[1]);
      6: { hlineto }
        if HasArguments(Machine, 1) then
          LineTo(Machine, Outline, Machine.Stack[0], 0);
      7: { vlineto }
        if HasArguments(Machine, 1) then
          LineTo(Machine, Outline, 0, Machine.Stack[0]);
      8: { rrcurveto }
        if HasArguments(Machine, 6) then
          CurveTo(Machine, Outline, Machine.Stack[0], Machine.Stack[1], Machine.Stack[2], Machine.Stack[3],
            Machine.Stack[4], Machine.Stack[5]);
      9: { closepath }
        CloseContour(Machine, Outline);
      10: { callsubr }
        begin
          Number := SafeRound(Pop(Machine));
          if Machine.Failed or (Number < 0) or (Number >= Length(Context.Subroutines)) or
             (Context.Subroutines[Number] = nil) then
          begin
            Machine.Failed := True;
            Exit;
          end;
          Run(Machine, Context, Context.Subroutines[Number], Depth + 1, Outline);
          Continue;
        end;
      11: { return }
        Exit;
      12:
        begin
          if Position >= Length(CharString) then
          begin
            Machine.Failed := True;
            Exit;
          end;
          First := CharString[Position];
          Inc(Position);
          DoEscape(Machine, Context, First, Outline);
          Continue;
        end;
      13: { hsbw }
        if HasArguments(Machine, 2) then
        begin
          Machine.X := Machine.OriginX + Machine.Stack[0];
          Machine.Y := Machine.OriginY;
          Machine.Advance := Machine.Stack[1];
        end;
      14: { endchar }
        begin
          CloseContour(Machine, Outline);
          Machine.Finished := True;
          Exit;
        end;
      21: { rmoveto }
        if HasArguments(Machine, 2) then
          MoveTo(Machine, Outline, Machine.Stack[0], Machine.Stack[1]);
      22: { hmoveto }
        if HasArguments(Machine, 1) then
          MoveTo(Machine, Outline, Machine.Stack[0], 0);
      30: { vhcurveto }
        if HasArguments(Machine, 4) then
          CurveTo(Machine, Outline, 0, Machine.Stack[0], Machine.Stack[1], Machine.Stack[2], Machine.Stack[3], 0);
      31: { hvcurveto }
        if HasArguments(Machine, 4) then
          CurveTo(Machine, Outline, Machine.Stack[0], 0, Machine.Stack[1], Machine.Stack[2], 0, Machine.Stack[3]);
    end;
    { Every operator but the arithmetic and subroutine ones clears the
      stack. }
    Machine.Count := 0;
  end;
end;

function PointsInReason(const Outline: TGlyphOutline): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Outline.PointCount - 1 do
    if not ((Abs(Outline.Points[Index].X) <= Farthest) and (Abs(Outline.Points[Index].Y) <= Farthest)) then
      Exit(False);
  Result := True;
end;

function RunType1CharString(const Context: TType1CharStringContext; Glyph: LongInt; out Outline: TGlyphOutline;
  out Advance: Double): Boolean;
var
  Machine: PType1Machine;
begin
  ClearOutline(Outline);
  Advance := 0;
  Result := False;
  if (Glyph < 0) or (Glyph >= Length(Context.CharStrings)) then
    Exit;
  New(Machine);
  try
    FillChar(Machine^, SizeOf(Machine^), 0);
    Run(Machine^, Context, Context.CharStrings[Glyph], 0, Outline);
    CloseContour(Machine^, Outline);
    Result := not Machine^.Failed and PointsInReason(Outline) and (Abs(Machine^.Advance) <= Farthest);
    if Result then
      Advance := Machine^.Advance;
  finally
    Dispose(Machine);
  end;
  if not Result then
    ClearOutline(Outline);
end;

end.
