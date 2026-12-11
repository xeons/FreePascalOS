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
  Drawing mesh shadings (types 4 to 7) in device pixels: Gouraud
  triangles and patches cut into them.

  A TShadingCanvas is a box of pixels, each with a colour and whether
  the shading covers it. A triangle covers the pixels whose centres lie
  inside it, a centre on an edge belonging to the triangle on its right
  or below it, so triangles sharing an edge leave neither gap nor
  overlap; inside, the values (components or the parameter t) are
  interpolated linearly in device space and turned into colour at every
  pixel. Later triangles paint over earlier ones.

  A patch is mapped to device space through its control points (affine
  maps keep Bezier surfaces) and evaluated on a grid fine enough that
  the chords of its curves stay within a quarter pixel and no cell
  spans more than CellLength pixels, at most MaximumPatchSteps steps
  each way; a whole mesh makes at most about MaximumMeshTriangles
  triangles, patches getting coarser grids when there are many. The
  values follow the corners bilinearly in (u, v) (8.7.4.5.7).
}
unit Pdf.Shadings.Triangles;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Geometry,
  Pdf.Raster,
  Pdf.Shadings.Colors,
  Pdf.Shadings.Meshes;

const
  MaximumPatchSteps = 64;
  MaximumMeshTriangles = 2000000;
  CellLength = 6;

type
  TShadingCanvas = class
  private
    FColorMap: TShadingColorMap;
    FBox: TPixelBox;
    FWidth: LongInt;
    FPatchCellLimit: LongInt;
    FGridPoints: array of TPdfPoint;
    FGridValues: array of Double;
    procedure FillRow(Y, XStart, XEnd: LongInt; const Origin: TPdfPoint; Values, XGradient, YGradient: PDouble);
    procedure DrawPatch(const Patch: TMeshPatch; Mesh: TShadingMesh; const ToDevice: TPdfMatrix);
  public
    { Per pixel of Box, row by row: its colour and whether it is covered
      (255) or not (0). }
    Colors: array of LongWord;
    Covered: array of Byte;
    constructor Create(ColorMap: TShadingColorMap);
    { Starts again on Box, nothing covered. }
    procedure Start(const Box: TPixelBox);
    { A triangle in device space with the values of its corners. }
    procedure DrawTriangle(const First, Second, Third: TPdfPoint; FirstValues, SecondValues, ThirdValues: PDouble);
    procedure DrawMesh(Mesh: TShadingMesh; const ToDevice: TPdfMatrix);
    property Box: TPixelBox read FBox;
  end;

implementation

uses
  Math;

const
  CoordinateLimit = 1e9;

constructor TShadingCanvas.Create(ColorMap: TShadingColorMap);
begin
  inherited Create;
  FColorMap := ColorMap;
  FPatchCellLimit := MaximumPatchSteps * MaximumPatchSteps;
end;

procedure TShadingCanvas.Start(const Box: TPixelBox);
var
  Count: SizeInt;
begin
  FBox := Box;
  FWidth := Max(0, Box.Right - Box.Left);
  Count := SizeInt(FWidth) * Max(0, Box.Bottom - Box.Top);
  if Length(Colors) < Count then
  begin
    Colors := nil;
    Covered := nil;
    SetLength(Colors, Count);
    SetLength(Covered, Count);
  end;
  if Count > 0 then
    FillChar(Covered[0], Count, 0);
end;

function IsUsablePoint(const Point: TPdfPoint): Boolean; inline;
begin
  Result := not (IsNan(Point.X) or IsNan(Point.Y)) and (Abs(Point.X) < CoordinateLimit) and
    (Abs(Point.Y) < CoordinateLimit);
end;

{ Where the edge from Start to Finish crosses the line at height Y, if it
  does (Y inside [top, bottom) of the edge). The ends are put in one order
  first, so both triangles of a shared edge get the same X. }
function EdgeCrossing(Start, Finish: TPdfPoint; Y: Double; out X: Double): Boolean;
var
  Swap: TPdfPoint;
begin
  X := 0;
  if (Start.Y > Finish.Y) or ((Start.Y = Finish.Y) and (Start.X > Finish.X)) then
  begin
    Swap := Start;
    Start := Finish;
    Finish := Swap;
  end;
  if not ((Start.Y <= Y) and (Y < Finish.Y)) then
    Exit(False);
  X := Start.X + (Y - Start.Y) * (Finish.X - Start.X) / (Finish.Y - Start.Y);
  Result := True;
end;

{ The first whole pixel whose centre is at or after Position, kept
  within Low..High. }
function FirstCentreAtOrAfter(Position: Double; Low, High: LongInt): LongInt;
var
  Shifted: Double;
begin
  Shifted := Position - 0.5;
  if Shifted <= Low then
    Exit(Low);
  if Shifted >= High then
    Exit(High);
  Result := Ceil(Shifted);
end;

procedure TShadingCanvas.FillRow(Y, XStart, XEnd: LongInt; const Origin: TPdfPoint; Values, XGradient,
  YGradient: PDouble);
var
  Current: array[0..31] of Double;
  Count, Index, X: LongInt;
  CentreX, CentreY: Double;
  Offset: SizeInt;
begin
  Count := FColorMap.ValueCount;
  CentreX := XStart + 0.5 - Origin.X;
  CentreY := Y + 0.5 - Origin.Y;
  for Index := 0 to Count - 1 do
    Current[Index] := Values[Index] + XGradient[Index] * CentreX + YGradient[Index] * CentreY;
  Offset := SizeInt(Y - FBox.Top) * FWidth - FBox.Left;
  if FColorMap.UsesParameter then
    for X := XStart to XEnd - 1 do
    begin
      Colors[Offset + X] := FColorMap.ColorOfParameter(Current[0]);
      Covered[Offset + X] := 255;
      Current[0] := Current[0] + XGradient[0];
    end
  else
    for X := XStart to XEnd - 1 do
    begin
      Colors[Offset + X] := FColorMap.ColorOfValues(@Current[0]);
      Covered[Offset + X] := 255;
      for Index := 0 to Count - 1 do
        Current[Index] := Current[Index] + XGradient[Index];
    end;
end;

procedure TShadingCanvas.DrawTriangle(const First, Second, Third: TPdfPoint; FirstValues, SecondValues,
  ThirdValues: PDouble);
var
  XGradient, YGradient: array[0..31] of Double;
  Determinant, Top, Bottom, CentreY, Crossing, Left, Right: Double;
  Index, Y, YStart, YEnd, XStart, XEnd, Found: LongInt;
  FirstDelta, SecondDelta: Double;
begin
  if not (IsUsablePoint(First) and IsUsablePoint(Second) and IsUsablePoint(Third)) then
    Exit;
  Determinant := (Second.X - First.X) * (Third.Y - First.Y) - (Third.X - First.X) * (Second.Y - First.Y);
  if Abs(Determinant) < 1e-12 then
    Exit;
  Top := Min(First.Y, Min(Second.Y, Third.Y));
  Bottom := Max(First.Y, Max(Second.Y, Third.Y));
  if (Bottom - 0.5 <= FBox.Top) or (Top - 0.5 >= FBox.Bottom) then
    Exit;
  if (Max(First.X, Max(Second.X, Third.X)) - 0.5 <= FBox.Left) or
    (Min(First.X, Min(Second.X, Third.X)) - 0.5 >= FBox.Right) then
    Exit;
  for Index := 0 to FColorMap.ValueCount - 1 do
  begin
    FirstDelta := SecondValues[Index] - FirstValues[Index];
    SecondDelta := ThirdValues[Index] - FirstValues[Index];
    XGradient[Index] := (FirstDelta * (Third.Y - First.Y) - SecondDelta * (Second.Y - First.Y)) / Determinant;
    YGradient[Index] := (SecondDelta * (Second.X - First.X) - FirstDelta * (Third.X - First.X)) / Determinant;
  end;
  YStart := FirstCentreAtOrAfter(Top, FBox.Top, FBox.Bottom);
  YEnd := FirstCentreAtOrAfter(Bottom, FBox.Top, FBox.Bottom);
  for Y := YStart to YEnd - 1 do
  begin
    CentreY := Y + 0.5;
    Found := 0;
    Left := 0;
    Right := 0;
    if EdgeCrossing(First, Second, CentreY, Crossing) then
    begin
      Left := Crossing;
      Right := Crossing;
      Inc(Found);
    end;
    if EdgeCrossing(Second, Third, CentreY, Crossing) then
    begin
      if Found = 0 then
      begin
        Left := Crossing;
        Right := Crossing;
      end
      else
      begin
        Left := Min(Left, Crossing);
        Right := Max(Right, Crossing);
      end;
      Inc(Found);
    end;
    if EdgeCrossing(Third, First, CentreY, Crossing) then
    begin
      if Found = 0 then
      begin
        Left := Crossing;
        Right := Crossing;
      end
      else
      begin
        Left := Min(Left, Crossing);
        Right := Max(Right, Crossing);
      end;
      Inc(Found);
    end;
    if Found < 2 then
      Continue;
    XStart := FirstCentreAtOrAfter(Left, FBox.Left, FBox.Right);
    XEnd := FirstCentreAtOrAfter(Right, FBox.Left, FBox.Right);
    if XEnd > XStart then
      FillRow(Y, XStart, XEnd, First, FirstValues, @XGradient[0], @YGradient[0]);
  end;
end;

{ The four cubic Bernstein weights at Position. }
procedure BernsteinWeights(Position: Double; out Weights: array of Double);
var
  Rest: Double;
begin
  Rest := 1 - Position;
  Weights[0] := Rest * Rest * Rest;
  Weights[1] := 3 * Position * Rest * Rest;
  Weights[2] := 3 * Position * Position * Rest;
  Weights[3] := Position * Position * Position;
end;

function Distance(const First, Second: TPdfPoint): Double;
begin
  Result := Hypot(Second.X - First.X, Second.Y - First.Y);
end;

function SecondDifference(const First, Second, Third: TPdfPoint): Double;
begin
  Result := Hypot(First.X - 2 * Second.X + Third.X, First.Y - 2 * Second.Y + Third.Y);
end;

{ Steps along one direction of a patch: enough that each cubic's chords
  stay within a quarter pixel (the chord error of n steps is at most
  max |second derivative| / (8 n^2), the second derivative at most six
  times the largest second difference) and cells are at most CellLength
  pixels long. AlongU: curves P[0..3, J]; otherwise P[I, 0..3]. }
function PatchSteps(const Points: TPatchPoints; AlongU: Boolean): LongInt;
var
  Line, Index: LongInt;
  Bend, Length, Steps: Double;
  Curve: array[0..3] of TPdfPoint;
begin
  Bend := 0;
  Length := 0;
  for Line := 0 to 3 do
  begin
    for Index := 0 to 3 do
      if AlongU then
        Curve[Index] := Points[Index, Line]
      else
        Curve[Index] := Points[Line, Index];
    Bend := Max(Bend, Max(SecondDifference(Curve[0], Curve[1], Curve[2]),
      SecondDifference(Curve[1], Curve[2], Curve[3])));
    Length := Max(Length, Distance(Curve[0], Curve[1]) + Distance(Curve[1], Curve[2]) +
      Distance(Curve[2], Curve[3]));
  end;
  Steps := Max(Sqrt(Bend * 6 / (8 * 0.25)), Length / CellLength);
  if IsNan(Steps) or (Steps > MaximumPatchSteps) then
    Result := MaximumPatchSteps
  else
    Result := Max(1, Ceil(Steps));
end;

procedure TShadingCanvas.DrawPatch(const Patch: TMeshPatch; Mesh: TShadingMesh; const ToDevice: TPdfMatrix);
var
  Points: TPatchPoints;
  I, J, StepsU, StepsV, StepU, StepV, Index, Count, Corner: LongInt;
  Left, Right, Top, Bottom, U, V: Double;
  WeightsU, WeightsV: array[0..3] of Double;
  CornerWeights: array[0..3] of Double;
  Point: TPdfPoint;
  Values: PDouble;
begin
  Left := Infinity;
  Right := -Infinity;
  Top := Infinity;
  Bottom := -Infinity;
  for I := 0 to 3 do
    for J := 0 to 3 do
    begin
      Points[I, J] := ApplyMatrix(ToDevice, Patch.Points[I, J].X, Patch.Points[I, J].Y);
      if not IsUsablePoint(Points[I, J]) then
        Exit;
      Left := Min(Left, Points[I, J].X);
      Right := Max(Right, Points[I, J].X);
      Top := Min(Top, Points[I, J].Y);
      Bottom := Max(Bottom, Points[I, J].Y);
    end;
  if (Right < FBox.Left) or (Left > FBox.Right) or (Bottom < FBox.Top) or (Top > FBox.Bottom) then
    Exit;
  StepsU := PatchSteps(Points, True);
  StepsV := PatchSteps(Points, False);
  while StepsU * StepsV > FPatchCellLimit do
    if StepsU >= StepsV then
      StepsU := Max(1, StepsU div 2)
    else
      StepsV := Max(1, StepsV div 2);
  Count := FColorMap.ValueCount;
  SetLength(FGridPoints, (StepsU + 1) * (StepsV + 1));
  SetLength(FGridValues, (StepsU + 1) * (StepsV + 1) * Count);
  for StepU := 0 to StepsU do
  begin
    U := StepU / StepsU;
    BernsteinWeights(U, WeightsU);
    for StepV := 0 to StepsV do
    begin
      V := StepV / StepsV;
      BernsteinWeights(V, WeightsV);
      Point.X := 0;
      Point.Y := 0;
      for I := 0 to 3 do
        for J := 0 to 3 do
        begin
          Point.X := Point.X + Points[I, J].X * WeightsU[I] * WeightsV[J];
          Point.Y := Point.Y + Points[I, J].Y * WeightsU[I] * WeightsV[J];
        end;
      Index := StepU * (StepsV + 1) + StepV;
      FGridPoints[Index] := Point;
      CornerWeights[0] := (1 - U) * (1 - V);
      CornerWeights[1] := (1 - U) * V;
      CornerWeights[2] := U * V;
      CornerWeights[3] := U * (1 - V);
      for I := 0 to Count - 1 do
        FGridValues[Index * Count + I] := 0;
      for Corner := 0 to 3 do
      begin
        Values := Mesh.ValueSet(Patch.FirstValueSet + Corner);
        for I := 0 to Count - 1 do
          FGridValues[Index * Count + I] := FGridValues[Index * Count + I] + CornerWeights[Corner] * Values[I];
      end;
    end;
  end;
  for StepU := 0 to StepsU - 1 do
    for StepV := 0 to StepsV - 1 do
    begin
      Index := StepU * (StepsV + 1) + StepV;
      DrawTriangle(FGridPoints[Index], FGridPoints[Index + StepsV + 1], FGridPoints[Index + 1],
        @FGridValues[Index * Count], @FGridValues[(Index + StepsV + 1) * Count], @FGridValues[(Index + 1) * Count]);
      DrawTriangle(FGridPoints[Index + StepsV + 1], FGridPoints[Index + StepsV + 2], FGridPoints[Index + 1],
        @FGridValues[(Index + StepsV + 1) * Count], @FGridValues[(Index + StepsV + 2) * Count],
        @FGridValues[(Index + 1) * Count]);
    end;
end;

procedure TShadingCanvas.DrawMesh(Mesh: TShadingMesh; const ToDevice: TPdfMatrix);
var
  Index, Base: SizeInt;
  Corners: array[0..2] of TPdfPoint;
  Corner, Vertex: LongInt;
  Usable: Boolean;
begin
  if (Mesh = nil) or (Mesh.ValueCount <> FColorMap.ValueCount) then
    Exit;
  for Index := 0 to Mesh.TriangleCount - 1 do
  begin
    Base := 3 * Index;
    Usable := True;
    for Corner := 0 to 2 do
    begin
      Vertex := Mesh.Triangles[Base + Corner];
      if (Vertex < 0) or (Vertex >= Mesh.VertexCount) then
        Usable := False
      else
        Corners[Corner] := ApplyMatrix(ToDevice, Mesh.Points[Vertex].X, Mesh.Points[Vertex].Y);
    end;
    if Usable then
      DrawTriangle(Corners[0], Corners[1], Corners[2], Mesh.ValueSet(Mesh.Triangles[Base]),
        Mesh.ValueSet(Mesh.Triangles[Base + 1]), Mesh.ValueSet(Mesh.Triangles[Base + 2]));
  end;
  if Mesh.PatchCount > 0 then
  begin
    FPatchCellLimit := Max(4, Min(MaximumPatchSteps * MaximumPatchSteps,
      MaximumMeshTriangles div (2 * Mesh.PatchCount)));
    for Index := 0 to Mesh.PatchCount - 1 do
      DrawPatch(Mesh.Patches[Index], Mesh, ToDevice);
  end;
end;

end.
