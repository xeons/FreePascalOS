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
  SVG filter graphs (Filter Effects 1, sections 9 to 15), as a CSS
  filter: url(#id) draws them.

  A graph is the referenced filter element turned into plain records
  when the display list is built (Web.Paint.FilterReferences): its
  filter region and each primitive's subregion in CSS pixels from the
  filtered box's border box origin, the primitives' numbers resolved,
  their inputs as indices. Evaluating it works on the group's surface:
  the source graphic is the surface within the filter region; each
  primitive's result is an image of premultiplied RGBA floats over the
  region (in linearRGB or sRGB, as its color-interpolation-filters
  says; inputs are converted when they differ), cleared outside its
  subregion; the last result, back in sRGB, becomes the surface (clear
  outside the region).

  Drawn: feFlood, feOffset, feGaussianBlur (three box blurs, as the
  specification allows), feColorMatrix, feComponentTransfer,
  feComposite, feBlend, feMerge, feMorphology, feTile, feDropShadow,
  feDisplacementMap and feConvolveMatrix (a kernel element per device
  pixel). feImage, feTurbulence and the lighting primitives give
  transparent black.
}
unit Svg.FilterGraphs;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Surfaces;

const
  { Inputs that are not other primitives' results. }
  FilterInputSourceGraphic = -1;
  FilterInputSourceAlpha = -2;
  { The previous primitive's result (the source graphic for the first). }
  FilterInputPrevious = -3;
  { BackgroundImage, FillPaint and the like: transparent black. }
  FilterInputNone = -4;

type
  TFilterPrimitiveKind = (fpUnsupported, fpFlood, fpOffset, fpGaussianBlur, fpColorMatrix, fpComponentTransfer,
    fpComposite, fpBlend, fpMerge, fpMorphology, fpTile, fpDropShadow, fpDisplacementMap,
    fpConvolveMatrix);

  TTransferKind = (tkIdentity, tkTable, tkDiscrete, tkLinear, tkGamma);

  TFilterNumbers = array of Single;

  TTransferFunction = record
    Kind: TTransferKind;
    Values: TFilterNumbers;
    Slope, Intercept, Amplitude, Exponent, Offset: Single;
  end;

  TFilterPrimitive = record
    Kind: TFilterPrimitiveKind;
    Input, Input2: Integer;
    { feMerge's nodes. }
    Inputs: array of Integer;
    { The subregion, CSS px from the box's origin. }
    X, Y, Width, Height: Single;
    { color-interpolation-filters: linearRGB (else sRGB). }
    Linear: Boolean;
    { What the kind needs: feColorMatrix's 20 values; the blur's and
      drop shadow's deviations (0, 1) and offsets (2, 3); feOffset's
      offsets; feComposite's k1 to k4; feMorphology's radii;
      feDisplacementMap's scale. Lengths in CSS px. }
    Numbers: TFilterNumbers;
    { feComposite's operator, feBlend's mode, feMorphology's (0 erode,
      1 dilate), feColorMatrix's type, feDisplacementMap's channels
      (Mode, Mode2: 0 R, 1 G, 2 B, 3 A). }
    Mode, Mode2: Integer;
    { feFlood's and feDropShadow's colour: sRGB, unpremultiplied, 0..1. }
    Red, Green, Blue, Alpha: Single;
    Transfer: array[0..3] of TTransferFunction;
    { Its colour is currentcolor (Filter Effects 1, tainted filter
      primitives): what it makes must not steer a displacement map. }
    Tainted: Boolean;
  end;

  TFilterGraph = record
    { The filter region, CSS px from the box's origin. }
    X, Y, Width, Height: Single;
    Primitives: array of TFilterPrimitive;
    { The source graphic is tainted (an earlier currentcolor drop-shadow
      of the filter list). }
    SourceTainted: Boolean;
  end;

const
  { feComposite operators. }
  CompositeOver = 0;
  CompositeIn = 1;
  CompositeOut = 2;
  CompositeAtop = 3;
  CompositeXor = 4;
  CompositeArithmetic = 5;
  CompositeLighter = 6;
  { feBlend modes. }
  BlendNormal = 0;
  BlendMultiply = 1;
  BlendScreen = 2;
  BlendDarken = 3;
  BlendLighten = 4;
  BlendOverlay = 5;
  BlendColorDodge = 6;
  BlendColorBurn = 7;
  BlendHardLight = 8;
  BlendSoftLight = 9;
  BlendDifference = 10;
  BlendExclusion = 11;
  { feColorMatrix types. }
  MatrixValues = 0;
  MatrixSaturate = 1;
  MatrixHueRotate = 2;
  MatrixLuminanceToAlpha = 3;

{ Filters the surface (unpremultiplied ARGB, Stride = Width) with Graph:
  the box's border box origin is at BoxLeft, BoxTop in the surface's
  pixels, Scale device pixels to the CSS pixel. }
procedure ApplyFilterGraph(var Surface: TSurface; const Graph: TFilterGraph; BoxLeft, BoxTop, Scale: Double);

implementation

uses
  Math, Drawing.Colors;

const
  MaximumSide = 4096;

type
  TPlane = array of Single;

  TFilterResult = record
    Plane: TPlane;
    Linear: Boolean;
    Tainted: Boolean;
    { The subregion, pixels of the region. }
    Left, Top, Right, Bottom: LongInt;
  end;

  TEvaluation = record
    Width, Height: LongInt;
    Scale: Double;
    { The region's origin, CSS px from the box's origin. }
    OriginX, OriginY: Double;
    Source: TPlane;
    SourceTainted: Boolean;
    Results: array of TFilterResult;
  end;

var
  SrgbTable, LinearTable: array[0..4095] of Single;
  TablesReady: Boolean;

procedure PrepareTables;
var
  Index: Integer;
  Value: Double;
begin
  if TablesReady then
    Exit;
  for Index := 0 to High(SrgbTable) do
  begin
    Value := Index / High(SrgbTable);
    if Value <= 0.0031308 then
      SrgbTable[Index] := Value * 12.92
    else
      SrgbTable[Index] := 1.055 * Power(Value, 1 / 2.4) - 0.055;
    if Value <= 0.04045 then
      LinearTable[Index] := Value / 12.92
    else
      LinearTable[Index] := Power((Value + 0.055) / 1.055, 2.4);
  end;
  TablesReady := True;
end;

function SrgbToLinear(Value: Single): Single;
begin
  if Value <= 0.04045 then
    Result := Value / 12.92
  else
    Result := Power((Value + 0.055) / 1.055, 2.4);
end;

function LinearToSrgb(Value: Single): Single; inline;
begin
  if Value <= 0 then
    Result := 0
  else if Value >= 1 then
    Result := 1
  else
    Result := SrgbTable[Round(Value * High(SrgbTable))];
end;

function Clamp01(Value: Single): Single; inline;
begin
  if Value < 0 then
    Result := 0
  else if Value > 1 then
    Result := 1
  else
    Result := Value;
end;

function NewPlane(const State: TEvaluation): TPlane;
begin
  Result := nil;
  SetLength(Result, State.Width * State.Height * 4);
  if Length(Result) > 0 then
    FillChar(Result[0], Length(Result) * SizeOf(Single), 0);
end;

{ The plane in the other colour space (premultiplied both ways). }
function ConvertPlane(const Plane: TPlane; ToLinear: Boolean): TPlane;
var
  Index, Channel: LongInt;
  Alpha, Value: Single;
begin
  Result := Copy(Plane);
  Index := 0;
  while Index < Length(Result) do
  begin
    Alpha := Result[Index + 3];
    if Alpha > 0 then
      for Channel := 0 to 2 do
      begin
        Value := Clamp01(Result[Index + Channel] / Alpha);
        if ToLinear then
          Value := LinearTable[Round(Value * High(LinearTable))]
        else
          Value := LinearToSrgb(Value);
        Result[Index + Channel] := Value * Alpha;
      end;
    Inc(Index, 4);
  end;
end;

{ Zeroes the plane outside Left..Right, Top..Bottom. }
procedure ClipPlane(var Plane: TPlane; const State: TEvaluation; Left, Top, Right, Bottom: LongInt);
var
  X, Y: LongInt;
begin
  for Y := 0 to State.Height - 1 do
    for X := 0 to State.Width - 1 do
      if (X < Left) or (X >= Right) or (Y < Top) or (Y >= Bottom) then
        FillChar(Plane[(Y * State.Width + X) * 4], 4 * SizeOf(Single), 0);
end;

{ An input's image in the wanted colour space (a copy to change). }
function InputPlane(const State: TEvaluation; Reference, Current: Integer; Linear: Boolean): TPlane;
var
  Index: LongInt;
begin
  if Reference = FilterInputPrevious then
  begin
    if Current = 0 then
      Reference := FilterInputSourceGraphic
    else
      Reference := Current - 1;
  end;
  if Reference >= Current then
    Reference := FilterInputNone;
  case Reference of
    FilterInputSourceGraphic:
      if Linear then
        Result := ConvertPlane(State.Source, True)
      else
        Result := Copy(State.Source);
    FilterInputSourceAlpha:
      begin
        Result := Copy(State.Source);
        Index := 0;
        while Index < Length(Result) do
        begin
          Result[Index] := 0;
          Result[Index + 1] := 0;
          Result[Index + 2] := 0;
          Inc(Index, 4);
        end;
      end;
    FilterInputNone:
      Result := NewPlane(State);
  else
    if State.Results[Reference].Linear = Linear then
      Result := Copy(State.Results[Reference].Plane)
    else
      Result := ConvertPlane(State.Results[Reference].Plane, Linear);
  end;
end;

{ The subregion an input stands for (the whole region for the standard
  inputs). }
procedure InputSubregion(const State: TEvaluation; Reference, Current: Integer;
  out Left, Top, Right, Bottom: LongInt);
begin
  if Reference = FilterInputPrevious then
    Reference := Current - 1;
  if (Reference >= 0) and (Reference < Current) then
  begin
    Left := State.Results[Reference].Left;
    Top := State.Results[Reference].Top;
    Right := State.Results[Reference].Right;
    Bottom := State.Results[Reference].Bottom;
  end
  else
  begin
    Left := 0;
    Top := 0;
    Right := State.Width;
    Bottom := State.Height;
  end;
end;

function NumberAt(const Primitive: TFilterPrimitive; Index: Integer; Default: Single): Single;
begin
  if Index < Length(Primitive.Numbers) then
    Result := Primitive.Numbers[Index]
  else
    Result := Default;
end;

{ ---- primitives ---- }

procedure Flood(var Plane: TPlane; const State: TEvaluation; const Primitive: TFilterPrimitive);
var
  Index: LongInt;
  Red, Green, Blue, Alpha: Single;
begin
  Red := Primitive.Red;
  Green := Primitive.Green;
  Blue := Primitive.Blue;
  if Primitive.Linear then
  begin
    Red := SrgbToLinear(Red);
    Green := SrgbToLinear(Green);
    Blue := SrgbToLinear(Blue);
  end;
  Alpha := Primitive.Alpha;
  Index := 0;
  while Index < Length(Plane) do
  begin
    Plane[Index] := Red * Alpha;
    Plane[Index + 1] := Green * Alpha;
    Plane[Index + 2] := Blue * Alpha;
    Plane[Index + 3] := Alpha;
    Inc(Index, 4);
  end;
end;

function Shifted(const Plane: TPlane; const State: TEvaluation; ShiftX, ShiftY: LongInt): TPlane;
var
  X, Y, SourceX, SourceY: LongInt;
begin
  Result := NewPlane(State);
  for Y := 0 to State.Height - 1 do
  begin
    SourceY := Y - ShiftY;
    if (SourceY < 0) or (SourceY >= State.Height) then
      Continue;
    for X := 0 to State.Width - 1 do
    begin
      SourceX := X - ShiftX;
      if (SourceX < 0) or (SourceX >= State.Width) then
        Continue;
      Move(Plane[(SourceY * State.Width + SourceX) * 4], Result[(Y * State.Width + X) * 4], 4 * SizeOf(Single));
    end;
  end;
end;

{ One box blur along a line of Count values Step apart (4 channels):
  each output the mean of the inputs from Before before to After after. }
procedure BoxBlurLine(var Line: array of Single; Count, Before, After: LongInt; var Scratch: array of Single);
var
  Index, Channel, Size: LongInt;
  Sum: Double;
begin
  Size := Before + After + 1;
  for Index := 0 to Count * 4 - 1 do
    Scratch[Index] := Line[Index];
  for Channel := 0 to 3 do
  begin
    Sum := 0;
    for Index := -Before to After - 1 do
      if (Index >= 0) and (Index < Count) then
        Sum := Sum + Scratch[Index * 4 + Channel];
    for Index := 0 to Count - 1 do
    begin
      if (Index + After >= 0) and (Index + After < Count) then
        Sum := Sum + Scratch[(Index + After) * 4 + Channel];
      Line[Index * 4 + Channel] := Sum / Size;
      if (Index - Before >= 0) and (Index - Before < Count) then
        Sum := Sum - Scratch[(Index - Before) * 4 + Channel];
    end;
  end;
end;

{ Filter Effects 1, 15.12: three box blurs of size d approximate the
  Gaussian (d even: two of them off centre one way and the other, the
  third one larger). }
procedure BlurAxis(var Plane: TPlane; const State: TEvaluation; Deviation: Double; Horizontal: Boolean);
var
  Size, Count, Lines, Line, Index, Pass: LongInt;
  Buffer, Scratch: array of Single;
  Before, After: array[0..2] of LongInt;
begin
  Size := Floor(Deviation * 3 * Sqrt(2 * Pi) / 4 + 0.5);
  if Size <= 1 then
    Exit;
  if Odd(Size) then
    for Pass := 0 to 2 do
    begin
      Before[Pass] := Size div 2;
      After[Pass] := Size div 2;
    end
  else
  begin
    Before[0] := Size div 2;
    After[0] := Size div 2 - 1;
    Before[1] := Size div 2 - 1;
    After[1] := Size div 2;
    Before[2] := Size div 2;
    After[2] := Size div 2;
  end;
  if Horizontal then
  begin
    Count := State.Width;
    Lines := State.Height;
  end
  else
  begin
    Count := State.Height;
    Lines := State.Width;
  end;
  Buffer := nil;
  Scratch := nil;
  SetLength(Buffer, Count * 4);
  SetLength(Scratch, Count * 4);
  for Line := 0 to Lines - 1 do
  begin
    for Index := 0 to Count - 1 do
      if Horizontal then
        Move(Plane[(Line * State.Width + Index) * 4], Buffer[Index * 4], 4 * SizeOf(Single))
      else
        Move(Plane[(Index * State.Width + Line) * 4], Buffer[Index * 4], 4 * SizeOf(Single));
    for Pass := 0 to 2 do
      BoxBlurLine(Buffer, Count, Before[Pass], After[Pass], Scratch);
    for Index := 0 to Count - 1 do
      if Horizontal then
        Move(Buffer[Index * 4], Plane[(Line * State.Width + Index) * 4], 4 * SizeOf(Single))
      else
        Move(Buffer[Index * 4], Plane[(Index * State.Width + Line) * 4], 4 * SizeOf(Single));
  end;
end;

procedure GaussianBlur(var Plane: TPlane; const State: TEvaluation; DeviationX, DeviationY: Double);
begin
  if (DeviationX < 0) or (DeviationY < 0) then
  begin
    FillChar(Plane[0], Length(Plane) * SizeOf(Single), 0);
    Exit;
  end;
  if DeviationX > 0 then
    BlurAxis(Plane, State, DeviationX * State.Scale, True);
  if DeviationY > 0 then
    BlurAxis(Plane, State, DeviationY * State.Scale, False);
end;

procedure SaturateValues(S: Single; out M: array of Single);
var
  Index: Integer;
begin
  for Index := 0 to 19 do
    M[Index] := 0;
  M[0] := 0.213 + 0.787 * S; M[1] := 0.715 - 0.715 * S; M[2] := 0.072 - 0.072 * S;
  M[5] := 0.213 - 0.213 * S; M[6] := 0.715 + 0.285 * S; M[7] := 0.072 - 0.072 * S;
  M[10] := 0.213 - 0.213 * S; M[11] := 0.715 - 0.715 * S; M[12] := 0.072 + 0.928 * S;
  M[18] := 1;
end;

procedure HueRotateValues(Degrees: Single; out M: array of Single);
var
  C, S: Double;
  Index: Integer;
begin
  for Index := 0 to 19 do
    M[Index] := 0;
  C := Cos(DegToRad(Degrees));
  S := Sin(DegToRad(Degrees));
  M[0] := 0.213 + C * 0.787 - S * 0.213; M[1] := 0.715 - C * 0.715 - S * 0.715; M[2] := 0.072 - C * 0.072 + S * 0.928;
  M[5] := 0.213 - C * 0.213 + S * 0.143; M[6] := 0.715 + C * 0.285 + S * 0.140; M[7] := 0.072 - C * 0.072 - S * 0.283;
  M[10] := 0.213 - C * 0.213 - S * 0.787;
  M[11] := 0.715 - C * 0.715 + S * 0.715;
  M[12] := 0.072 + C * 0.928 + S * 0.072;
  M[18] := 1;
end;

procedure ColorMatrix(var Plane: TPlane; const Primitive: TFilterPrimitive);
var
  M: array[0..19] of Single;
  Index, Row: LongInt;
  Value: array[0..3] of Single;
  Alpha: Single;
begin
  case Primitive.Mode of
    MatrixSaturate: SaturateValues(Clamp01(NumberAt(Primitive, 0, 1)), M);
    MatrixHueRotate: HueRotateValues(NumberAt(Primitive, 0, 0), M);
    MatrixLuminanceToAlpha:
      begin
        FillChar(M, SizeOf(M), 0);
        M[15] := 0.2125;
        M[16] := 0.7154;
        M[17] := 0.0721;
      end;
  else
    if Length(Primitive.Numbers) = 20 then
      for Row := 0 to 19 do
        M[Row] := Primitive.Numbers[Row]
    else
    begin
      FillChar(M, SizeOf(M), 0);
      M[0] := 1;
      M[6] := 1;
      M[12] := 1;
      M[18] := 1;
    end;
  end;
  Index := 0;
  while Index < Length(Plane) do
  begin
    Alpha := Plane[Index + 3];
    if Alpha > 0 then
    begin
      Value[0] := Plane[Index] / Alpha;
      Value[1] := Plane[Index + 1] / Alpha;
      Value[2] := Plane[Index + 2] / Alpha;
    end
    else
    begin
      Value[0] := 0;
      Value[1] := 0;
      Value[2] := 0;
    end;
    Value[3] := Alpha;
    Alpha := Clamp01(M[15] * Value[0] + M[16] * Value[1] + M[17] * Value[2] + M[18] * Value[3] + M[19]);
    for Row := 0 to 2 do
      Plane[Index + Row] := Clamp01(M[Row * 5] * Value[0] + M[Row * 5 + 1] * Value[1] + M[Row * 5 + 2] * Value[2] +
        M[Row * 5 + 3] * Value[3] + M[Row * 5 + 4]) * Alpha;
    Plane[Index + 3] := Alpha;
    Inc(Index, 4);
  end;
end;

function Transferred(const Func: TTransferFunction; Value: Single): Single;
var
  Count, Step: LongInt;
begin
  Result := Value;
  case Func.Kind of
    tkTable:
      begin
        Count := Length(Func.Values) - 1;
        if Count < 0 then
          Exit;
        if Count = 0 then
          Exit(Func.Values[0]);
        Step := Floor(Value * Count);
        if Step >= Count then
          Exit(Func.Values[Count]);
        if Step < 0 then
          Step := 0;
        Result := Func.Values[Step] + (Value * Count - Step) * (Func.Values[Step + 1] - Func.Values[Step]);
      end;
    tkDiscrete:
      begin
        Count := Length(Func.Values);
        if Count = 0 then
          Exit;
        Step := Floor(Value * Count);
        if Step >= Count then
          Step := Count - 1;
        if Step < 0 then
          Step := 0;
        Result := Func.Values[Step];
      end;
    tkLinear:
      Result := Func.Slope * Value + Func.Intercept;
    tkGamma:
      Result := Func.Amplitude * Power(Max(Value, 0), Func.Exponent) + Func.Offset;
  end;
  Result := Clamp01(Result);
end;

procedure ComponentTransfer(var Plane: TPlane; const Primitive: TFilterPrimitive);
var
  Index, Channel: LongInt;
  Value: array[0..3] of Single;
  Alpha: Single;
begin
  Index := 0;
  while Index < Length(Plane) do
  begin
    Alpha := Plane[Index + 3];
    for Channel := 0 to 2 do
      if Alpha > 0 then
        Value[Channel] := Plane[Index + Channel] / Alpha
      else
        Value[Channel] := 0;
    Value[3] := Alpha;
    for Channel := 0 to 3 do
      Value[Channel] := Transferred(Primitive.Transfer[Channel], Value[Channel]);
    for Channel := 0 to 2 do
      Plane[Index + Channel] := Value[Channel] * Value[3];
    Plane[Index + 3] := Value[3];
    Inc(Index, 4);
  end;
end;

{ Into First (in) with Second (in2) under it. }
procedure Composite(var First: TPlane; const Second: TPlane; const Primitive: TFilterPrimitive);
var
  Index, Channel: LongInt;
  A1, A2, K1, K2, K3, K4, Value: Single;
begin
  K1 := NumberAt(Primitive, 0, 0);
  K2 := NumberAt(Primitive, 1, 0);
  K3 := NumberAt(Primitive, 2, 0);
  K4 := NumberAt(Primitive, 3, 0);
  Index := 0;
  while Index < Length(First) do
  begin
    A1 := First[Index + 3];
    A2 := Second[Index + 3];
    for Channel := 0 to 3 do
    begin
      case Primitive.Mode of
        CompositeIn: Value := First[Index + Channel] * A2;
        CompositeOut: Value := First[Index + Channel] * (1 - A2);
        CompositeAtop: Value := First[Index + Channel] * A2 + Second[Index + Channel] * (1 - A1);
        CompositeXor: Value := First[Index + Channel] * (1 - A2) + Second[Index + Channel] * (1 - A1);
        CompositeLighter: Value := First[Index + Channel] + Second[Index + Channel];
        CompositeArithmetic:
          Value := K1 * First[Index + Channel] * Second[Index + Channel] + K2 * First[Index + Channel] +
            K3 * Second[Index + Channel] + K4;
      else
        Value := First[Index + Channel] + Second[Index + Channel] * (1 - A1);
      end;
      First[Index + Channel] := Clamp01(Value);
    end;
    { Premultiplied colours stay within the alpha. }
    for Channel := 0 to 2 do
      if First[Index + Channel] > First[Index + 3] then
        First[Index + Channel] := First[Index + 3];
    Inc(Index, 4);
  end;
end;

{ The separable blend functions of Compositing 1 (B(backdrop, source)). }
function BlendChannel(Mode: Integer; Backdrop, Source: Single): Single;
var
  D: Single;
begin
  case Mode of
    BlendMultiply: Result := Backdrop * Source;
    BlendScreen: Result := Backdrop + Source - Backdrop * Source;
    BlendDarken: Result := Min(Backdrop, Source);
    BlendLighten: Result := Max(Backdrop, Source);
    BlendOverlay:
      Result := BlendChannel(BlendHardLight, Source, Backdrop);
    BlendColorDodge:
      if Backdrop = 0 then
        Result := 0
      else if Source >= 1 then
        Result := 1
      else
        Result := Min(1, Backdrop / (1 - Source));
    BlendColorBurn:
      if Backdrop >= 1 then
        Result := 1
      else if Source <= 0 then
        Result := 0
      else
        Result := 1 - Min(1, (1 - Backdrop) / Source);
    BlendHardLight:
      if Source <= 0.5 then
        Result := Backdrop * 2 * Source
      else
        Result := BlendChannel(BlendScreen, Backdrop, 2 * Source - 1);
    BlendSoftLight:
      begin
        if Backdrop <= 0.25 then
          D := ((16 * Backdrop - 12) * Backdrop + 4) * Backdrop
        else
          D := Sqrt(Backdrop);
        if Source <= 0.5 then
          Result := Backdrop - (1 - 2 * Source) * Backdrop * (1 - Backdrop)
        else
          Result := Backdrop + (2 * Source - 1) * (D - Backdrop);
      end;
    BlendDifference: Result := Abs(Backdrop - Source);
    BlendExclusion: Result := Backdrop + Source - 2 * Backdrop * Source;
  else
    Result := Source;
  end;
end;

{ Into Source (in) over Backdrop (in2). }
procedure Blend(var Source: TPlane; const Backdrop: TPlane; Mode: Integer);
var
  Index, Channel: LongInt;
  AS_, AB, CS, CB: Single;
begin
  Index := 0;
  while Index < Length(Source) do
  begin
    AS_ := Source[Index + 3];
    AB := Backdrop[Index + 3];
    for Channel := 0 to 2 do
    begin
      if AS_ > 0 then
        CS := Source[Index + Channel] / AS_
      else
        CS := 0;
      if AB > 0 then
        CB := Backdrop[Index + Channel] / AB
      else
        CB := 0;
      Source[Index + Channel] := Clamp01((1 - AB) * Source[Index + Channel] + (1 - AS_) * Backdrop[Index + Channel] +
        AS_ * AB * BlendChannel(Mode, CB, CS));
    end;
    Source[Index + 3] := Clamp01(AS_ + AB - AS_ * AB);
    Inc(Index, 4);
  end;
end;

{ Top over Bottom, into Bottom. }
procedure Over(var Bottom: TPlane; const Top: TPlane);
var
  Index, Channel: LongInt;
  Alpha: Single;
begin
  Index := 0;
  while Index < Length(Bottom) do
  begin
    Alpha := Top[Index + 3];
    for Channel := 0 to 3 do
      Bottom[Index + Channel] := Top[Index + Channel] + Bottom[Index + Channel] * (1 - Alpha);
    Inc(Index, 4);
  end;
end;

procedure MorphologyAxis(var Plane: TPlane; const State: TEvaluation; Radius: LongInt; Horizontal, Dilate: Boolean);
var
  Source: TPlane;
  X, Y, Offset, NeighbourX, NeighbourY, Channel: LongInt;
  Value, Candidate: Single;
begin
  Source := Copy(Plane);
  for Y := 0 to State.Height - 1 do
    for X := 0 to State.Width - 1 do
      for Channel := 0 to 3 do
      begin
        if Dilate then
          Value := 0
        else
          Value := 1;
        for Offset := -Radius to Radius do
        begin
          NeighbourX := X;
          NeighbourY := Y;
          if Horizontal then
            Inc(NeighbourX, Offset)
          else
            Inc(NeighbourY, Offset);
          if (NeighbourX < 0) or (NeighbourX >= State.Width) or (NeighbourY < 0) or (NeighbourY >= State.Height) then
            Candidate := 0
          else
            Candidate := Source[(NeighbourY * State.Width + NeighbourX) * 4 + Channel];
          if Dilate then
            Value := Max(Value, Candidate)
          else
            Value := Min(Value, Candidate);
        end;
        Plane[(Y * State.Width + X) * 4 + Channel] := Value;
      end;
end;

procedure Tile(var Plane: TPlane; const Input: TPlane; const State: TEvaluation; Left, Top, Right, Bottom: LongInt);
var
  X, Y, SourceX, SourceY, TileWidth, TileHeight: LongInt;
begin
  TileWidth := Right - Left;
  TileHeight := Bottom - Top;
  if (TileWidth <= 0) or (TileHeight <= 0) then
  begin
    FillChar(Plane[0], Length(Plane) * SizeOf(Single), 0);
    Exit;
  end;
  for Y := 0 to State.Height - 1 do
  begin
    SourceY := Top + ((((Y - Top) mod TileHeight) + TileHeight) mod TileHeight);
    for X := 0 to State.Width - 1 do
    begin
      SourceX := Left + ((((X - Left) mod TileWidth) + TileWidth) mod TileWidth);
      Move(Input[(SourceY * State.Width + SourceX) * 4], Plane[(Y * State.Width + X) * 4], 4 * SizeOf(Single));
    end;
  end;
end;

procedure DropShadow(var Plane: TPlane; const State: TEvaluation; const Primitive: TFilterPrimitive);
var
  Shadow: TPlane;
  Index: LongInt;
  Red, Green, Blue, Alpha: Single;
begin
  Shadow := Copy(Plane);
  GaussianBlur(Shadow, State, NumberAt(Primitive, 0, 2), NumberAt(Primitive, 1, 2));
  Shadow := Shifted(Shadow, State, Round(NumberAt(Primitive, 2, 2) * State.Scale),
    Round(NumberAt(Primitive, 3, 2) * State.Scale));
  Red := Primitive.Red;
  Green := Primitive.Green;
  Blue := Primitive.Blue;
  if Primitive.Linear then
  begin
    Red := SrgbToLinear(Red);
    Green := SrgbToLinear(Green);
    Blue := SrgbToLinear(Blue);
  end;
  Index := 0;
  while Index < Length(Shadow) do
  begin
    Alpha := Shadow[Index + 3] * Primitive.Alpha;
    Shadow[Index] := Red * Alpha;
    Shadow[Index + 1] := Green * Alpha;
    Shadow[Index + 2] := Blue * Alpha;
    Shadow[Index + 3] := Alpha;
    Inc(Index, 4);
  end;
  Over(Shadow, Plane);
  Plane := Shadow;
end;

procedure DisplacementMap(var Plane: TPlane; const Map: TPlane; const State: TEvaluation;
  const Primitive: TFilterPrimitive);
var
  Source: TPlane;
  X, Y, SourceX, SourceY, At: LongInt;
  Scale, Alpha, ChannelX, ChannelY: Single;
begin
  Source := Copy(Plane);
  Scale := NumberAt(Primitive, 0, 0) * State.Scale;
  for Y := 0 to State.Height - 1 do
    for X := 0 to State.Width - 1 do
    begin
      At := (Y * State.Width + X) * 4;
      Alpha := Map[At + 3];
      if Primitive.Mode = 3 then
        ChannelX := Alpha
      else if Alpha > 0 then
        ChannelX := Map[At + Primitive.Mode] / Alpha
      else
        ChannelX := 0;
      if Primitive.Mode2 = 3 then
        ChannelY := Alpha
      else if Alpha > 0 then
        ChannelY := Map[At + Primitive.Mode2] / Alpha
      else
        ChannelY := 0;
      SourceX := Floor(X + 0.5 + Scale * (ChannelX - 0.5));
      SourceY := Floor(Y + 0.5 + Scale * (ChannelY - 0.5));
      if (SourceX < 0) or (SourceX >= State.Width) or (SourceY < 0) or (SourceY >= State.Height) then
        FillChar(Plane[At], 4 * SizeOf(Single), 0)
      else
        Move(Source[(SourceY * State.Width + SourceX) * 4], Plane[At], 4 * SizeOf(Single));
    end;
end;

{ feConvolveMatrix over the input's subregion (its edges are where the
  edge mode applies). }
procedure ConvolveMatrix(var Plane: TPlane; const State: TEvaluation; const Primitive: TFilterPrimitive;
  Left, Top, Right, Bottom: LongInt);
var
  Source: TPlane;
  OrderX, OrderY, TargetX, TargetY, X, Y, I, J, SampleX, SampleY, At, From, Channel, Width, Height: LongInt;
  Divisor, Bias, Weight, Alpha: Single;
  Sums: array[0..3] of Single;
  Outside: Boolean;
begin
  Width := Right - Left;
  Height := Bottom - Top;
  if (Width <= 0) or (Height <= 0) then
    Exit;
  Source := Copy(Plane);
  if Primitive.Mode2 = 1 then
  begin
    { Colours are convolved unpremultiplied when alpha is kept. }
    At := 0;
    while At < Length(Source) do
    begin
      if Source[At + 3] > 0 then
        for Channel := 0 to 2 do
          Source[At + Channel] := Source[At + Channel] / Source[At + 3];
      Inc(At, 4);
    end;
  end;
  OrderX := Round(Primitive.Numbers[0]);
  OrderY := Round(Primitive.Numbers[1]);
  Divisor := Primitive.Numbers[2];
  Bias := Primitive.Numbers[3];
  TargetX := Round(Primitive.Numbers[4]);
  TargetY := Round(Primitive.Numbers[5]);
  for Y := Top to Bottom - 1 do
    for X := Left to Right - 1 do
    begin
      Sums[0] := 0;
      Sums[1] := 0;
      Sums[2] := 0;
      Sums[3] := 0;
      for I := 0 to OrderY - 1 do
        for J := 0 to OrderX - 1 do
        begin
          SampleX := X - TargetX + J;
          SampleY := Y - TargetY + I;
          Outside := False;
          case Primitive.Mode of
            0:
              begin
                SampleX := Max(Left, Min(Right - 1, SampleX));
                SampleY := Max(Top, Min(Bottom - 1, SampleY));
              end;
            1:
              begin
                SampleX := Left + (((SampleX - Left) mod Width) + Width) mod Width;
                SampleY := Top + (((SampleY - Top) mod Height) + Height) mod Height;
              end;
          else
            Outside := (SampleX < Left) or (SampleX >= Right) or (SampleY < Top) or (SampleY >= Bottom);
          end;
          if Outside then
            Continue;
          Weight := Primitive.Numbers[6 + (OrderY - I - 1) * OrderX + (OrderX - J - 1)];
          From := (SampleY * State.Width + SampleX) * 4;
          for Channel := 0 to 3 do
            Sums[Channel] := Sums[Channel] + Source[From + Channel] * Weight;
        end;
      At := (Y * State.Width + X) * 4;
      if Primitive.Mode2 = 1 then
      begin
        Alpha := Plane[At + 3];
        for Channel := 0 to 2 do
          Plane[At + Channel] := Clamp01(Sums[Channel] / Divisor + Bias) * Alpha;
      end
      else
      begin
        Alpha := Clamp01(Sums[3] / Divisor + Bias);
        Plane[At + 3] := Alpha;
        for Channel := 0 to 2 do
          Plane[At + Channel] := Max(0, Min(Alpha, Sums[Channel] / Divisor + Bias * Alpha));
      end;
    end;
end;

{ ---- evaluation ---- }

{ Whether an input is tainted. }
function InputTainted(const State: TEvaluation; Reference, Current: Integer): Boolean;
begin
  if Reference = FilterInputPrevious then
  begin
    if Current = 0 then
      Reference := FilterInputSourceGraphic
    else
      Reference := Current - 1;
  end;
  if (Reference = FilterInputSourceGraphic) or (Reference = FilterInputSourceAlpha) then
    Result := State.SourceTainted
  else if (Reference >= 0) and (Reference < Current) then
    Result := State.Results[Reference].Tainted
  else
    Result := False;
end;

{ A primitive's result is tainted when it or one of its inputs is. }
function PrimitiveTainted(const State: TEvaluation; const Primitive: TFilterPrimitive; Current: Integer): Boolean;
var
  Node: Integer;
begin
  Result := Primitive.Tainted;
  case Primitive.Kind of
    fpFlood: ;
    fpMerge:
      for Node := 0 to High(Primitive.Inputs) do
        Result := Result or InputTainted(State, Primitive.Inputs[Node], Current);
    fpComposite, fpBlend, fpDisplacementMap:
      Result := Result or InputTainted(State, Primitive.Input, Current) or
        InputTainted(State, Primitive.Input2, Current);
  else
    Result := Result or InputTainted(State, Primitive.Input, Current);
  end;
end;

procedure Evaluate(var State: TEvaluation; const Graph: TFilterGraph);
var
  Index, Node, Radius, RadiusY: LongInt;
  Primitive: TFilterPrimitive;
  Plane, Second: TPlane;
  Left, Top, Right, Bottom: LongInt;
begin
  SetLength(State.Results, Length(Graph.Primitives));
  for Index := 0 to High(Graph.Primitives) do
  begin
    Primitive := Graph.Primitives[Index];
    case Primitive.Kind of
      fpFlood:
        begin
          Plane := NewPlane(State);
          Flood(Plane, State, Primitive);
        end;
      fpOffset:
        Plane := Shifted(InputPlane(State, Primitive.Input, Index, Primitive.Linear), State,
          Round(NumberAt(Primitive, 0, 0) * State.Scale), Round(NumberAt(Primitive, 1, 0) * State.Scale));
      fpGaussianBlur:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          GaussianBlur(Plane, State, NumberAt(Primitive, 0, 0), NumberAt(Primitive, 1, 0));
        end;
      fpColorMatrix:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          ColorMatrix(Plane, Primitive);
        end;
      fpComponentTransfer:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          ComponentTransfer(Plane, Primitive);
        end;
      fpComposite:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          Second := InputPlane(State, Primitive.Input2, Index, Primitive.Linear);
          Composite(Plane, Second, Primitive);
        end;
      fpBlend:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          Second := InputPlane(State, Primitive.Input2, Index, Primitive.Linear);
          Blend(Plane, Second, Primitive.Mode);
        end;
      fpMerge:
        begin
          Plane := NewPlane(State);
          for Node := 0 to High(Primitive.Inputs) do
            Over(Plane, InputPlane(State, Primitive.Inputs[Node], Index, Primitive.Linear));
        end;
      fpMorphology:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          Radius := Round(NumberAt(Primitive, 0, 0) * State.Scale);
          RadiusY := Round(NumberAt(Primitive, 1, NumberAt(Primitive, 0, 0)) * State.Scale);
          if (Radius > 0) and (RadiusY > 0) then
          begin
            MorphologyAxis(Plane, State, Radius, True, Primitive.Mode = 1);
            MorphologyAxis(Plane, State, RadiusY, False, Primitive.Mode = 1);
          end;
        end;
      fpTile:
        begin
          Plane := NewPlane(State);
          InputSubregion(State, Primitive.Input, Index, Left, Top, Right, Bottom);
          Tile(Plane, InputPlane(State, Primitive.Input, Index, Primitive.Linear), State, Left, Top, Right, Bottom);
        end;
      fpDropShadow:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          DropShadow(Plane, State, Primitive);
        end;
      fpConvolveMatrix:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          InputSubregion(State, Primitive.Input, Index, Left, Top, Right, Bottom);
          ConvolveMatrix(Plane, State, Primitive, Left, Top, Right, Bottom);
        end;
      fpDisplacementMap:
        begin
          Plane := InputPlane(State, Primitive.Input, Index, Primitive.Linear);
          { The map's colours are taken as they are. }
          { A tainted map displaces nothing. }
          if not InputTainted(State, Primitive.Input2, Index) then
          begin
            Second := InputPlane(State, Primitive.Input2, Index, Primitive.Linear);
            DisplacementMap(Plane, Second, State, Primitive);
          end;
        end;
    else
      Plane := NewPlane(State);
    end;
    { The subregion, in the region's pixels. }
    Left := Max(0, Floor((Primitive.X - State.OriginX) * State.Scale + 0.5));
    Top := Max(0, Floor((Primitive.Y - State.OriginY) * State.Scale + 0.5));
    Right := Min(State.Width, Floor((Primitive.X + Primitive.Width - State.OriginX) * State.Scale + 0.5));
    Bottom := Min(State.Height, Floor((Primitive.Y + Primitive.Height - State.OriginY) * State.Scale + 0.5));
    ClipPlane(Plane, State, Left, Top, Right, Bottom);
    State.Results[Index].Plane := Plane;
    State.Results[Index].Linear := Primitive.Linear;
    State.Results[Index].Tainted := PrimitiveTainted(State, Primitive, Index);
    State.Results[Index].Left := Left;
    State.Results[Index].Top := Top;
    State.Results[Index].Right := Max(Left, Right);
    State.Results[Index].Bottom := Max(Top, Bottom);
  end;
end;

procedure ApplyFilterGraph(var Surface: TSurface; const Graph: TFilterGraph; BoxLeft, BoxTop, Scale: Double);
var
  State: TEvaluation;
  RegionLeft, RegionTop, RegionRight, RegionBottom, X, Y, SurfaceX, SurfaceY, At: LongInt;
  Pixel: PLongWord;
  Color: LongWord;
  Alpha: Single;
  Output: TPlane;
begin
  if (Surface.Pixels = nil) or (Surface.Stride <> Surface.Width) then
    Exit;
  PrepareTables;
  RegionLeft := Floor(BoxLeft + Graph.X * Scale);
  RegionTop := Floor(BoxTop + Graph.Y * Scale);
  RegionRight := Ceil(BoxLeft + (Graph.X + Graph.Width) * Scale);
  RegionBottom := Ceil(BoxTop + (Graph.Y + Graph.Height) * Scale);
  State.Width := RegionRight - RegionLeft;
  State.Height := RegionBottom - RegionTop;
  Pixel := Surface.Pixels;
  if (State.Width <= 0) or (State.Height <= 0) or (Length(Graph.Primitives) = 0) or
    (State.Width > MaximumSide) or (State.Height > MaximumSide) then
  begin
    { An empty region (or one with nothing in it) draws nothing. }
    if (State.Width <= MaximumSide) and (State.Height <= MaximumSide) then
      FillChar(Pixel^, Surface.Width * Surface.Height * SizeOf(LongWord), 0);
    Exit;
  end;
  State.Scale := Scale;
  State.OriginX := (RegionLeft - BoxLeft) / Scale;
  State.OriginY := (RegionTop - BoxTop) / Scale;
  State.Source := NewPlane(State);
  State.SourceTainted := Graph.SourceTainted;
  for Y := 0 to State.Height - 1 do
  begin
    SurfaceY := RegionTop + Y;
    if (SurfaceY < 0) or (SurfaceY >= Surface.Height) then
      Continue;
    for X := 0 to State.Width - 1 do
    begin
      SurfaceX := RegionLeft + X;
      if (SurfaceX < 0) or (SurfaceX >= Surface.Width) then
        Continue;
      Color := Pixel[SurfaceY * Surface.Width + SurfaceX];
      Alpha := AlphaOf(Color) / 255;
      At := (Y * State.Width + X) * 4;
      State.Source[At] := RedOf(Color) / 255 * Alpha;
      State.Source[At + 1] := GreenOf(Color) / 255 * Alpha;
      State.Source[At + 2] := BlueOf(Color) / 255 * Alpha;
      State.Source[At + 3] := Alpha;
    end;
  end;
  Evaluate(State, Graph);
  Output := State.Results[High(State.Results)].Plane;
  if State.Results[High(State.Results)].Linear then
    Output := ConvertPlane(Output, False);
  for SurfaceY := 0 to Surface.Height - 1 do
    for SurfaceX := 0 to Surface.Width - 1 do
    begin
      X := SurfaceX - RegionLeft;
      Y := SurfaceY - RegionTop;
      if (X < 0) or (X >= State.Width) or (Y < 0) or (Y >= State.Height) then
      begin
        Pixel[SurfaceY * Surface.Width + SurfaceX] := 0;
        Continue;
      end;
      At := (Y * State.Width + X) * 4;
      Alpha := Clamp01(Output[At + 3]);
      if Alpha <= 0 then
        Pixel[SurfaceY * Surface.Width + SurfaceX] := 0
      else
        Pixel[SurfaceY * Surface.Width + SurfaceX] := ArgbColor(Round(Alpha * 255),
          Round(Clamp01(Output[At] / Alpha) * 255), Round(Clamp01(Output[At + 1] / Alpha) * 255),
          Round(Clamp01(Output[At + 2] / Alpha) * 255));
    end;
end;

end.
