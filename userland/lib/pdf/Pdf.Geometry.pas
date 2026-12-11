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
  PDF geometry (ISO 32000-1, 8.3): matrices [a b c d e f] taking
  (x, y) to (a x + c y + e, b x + d y + f), and rectangles given by two
  corners, kept with Left <= Right and Bottom <= Top (PDF's y goes up).

  MultiplyMatrices(First, Second) applies First then Second, as PDF's
  cm operator composes: the new CTM is MultiplyMatrices(Given, CTM).
}
unit Pdf.Geometry;

{$mode objfpc}
{$H+}

interface

type
  TPdfMatrix = record
    A: Double;
    B: Double;
    C: Double;
    D: Double;
    E: Double;
    F: Double;
  end;

  TPdfPoint = record
    X: Double;
    Y: Double;
  end;

  TPdfRectangle = record
    Left: Double;
    Bottom: Double;
    Right: Double;
    Top: Double;
  end;

function PdfMatrix(A, B, C, D, E, F: Double): TPdfMatrix;
function IdentityMatrix: TPdfMatrix;
{ First applied, then Second. }
function MultiplyMatrices(const First, Second: TPdfMatrix): TPdfMatrix;
function InvertMatrix(const Matrix: TPdfMatrix; out Inverse: TPdfMatrix): Boolean;
function ApplyMatrix(const Matrix: TPdfMatrix; X, Y: Double): TPdfPoint;
function ApplyMatrixToVector(const Matrix: TPdfMatrix; X, Y: Double): TPdfPoint;
{ The average scale (square root of the determinant's size). }
function MatrixScale(const Matrix: TPdfMatrix): Double;
function IsFiniteMatrix(const Matrix: TPdfMatrix): Boolean;

function PdfRectangle(X1, Y1, X2, Y2: Double): TPdfRectangle;
function RectangleWidth(const Rectangle: TPdfRectangle): Double;
function RectangleHeight(const Rectangle: TPdfRectangle): Double;
function IntersectRectangles(const First, Second: TPdfRectangle): TPdfRectangle;
function IsEmptyRectangle(const Rectangle: TPdfRectangle): Boolean;
{ The box around the rectangle's corners through Matrix. }
function TransformRectangle(const Matrix: TPdfMatrix; const Rectangle: TPdfRectangle): TPdfRectangle;
function PointInRectangle(const Rectangle: TPdfRectangle; X, Y: Double): Boolean;

implementation

uses
  Math;

function PdfMatrix(A, B, C, D, E, F: Double): TPdfMatrix;
begin
  Result.A := A;
  Result.B := B;
  Result.C := C;
  Result.D := D;
  Result.E := E;
  Result.F := F;
end;

function IdentityMatrix: TPdfMatrix;
begin
  Result := PdfMatrix(1, 0, 0, 1, 0, 0);
end;

function MultiplyMatrices(const First, Second: TPdfMatrix): TPdfMatrix;
begin
  Result.A := First.A * Second.A + First.B * Second.C;
  Result.B := First.A * Second.B + First.B * Second.D;
  Result.C := First.C * Second.A + First.D * Second.C;
  Result.D := First.C * Second.B + First.D * Second.D;
  Result.E := First.E * Second.A + First.F * Second.C + Second.E;
  Result.F := First.E * Second.B + First.F * Second.D + Second.F;
end;

function InvertMatrix(const Matrix: TPdfMatrix; out Inverse: TPdfMatrix): Boolean;
var
  Determinant: Double;
begin
  Determinant := Matrix.A * Matrix.D - Matrix.B * Matrix.C;
  if (Abs(Determinant) < 1e-12) or IsNan(Determinant) then
  begin
    Inverse := IdentityMatrix;
    Exit(False);
  end;
  Inverse.A := Matrix.D / Determinant;
  Inverse.B := -Matrix.B / Determinant;
  Inverse.C := -Matrix.C / Determinant;
  Inverse.D := Matrix.A / Determinant;
  Inverse.E := (Matrix.C * Matrix.F - Matrix.D * Matrix.E) / Determinant;
  Inverse.F := (Matrix.B * Matrix.E - Matrix.A * Matrix.F) / Determinant;
  Result := True;
end;

function ApplyMatrix(const Matrix: TPdfMatrix; X, Y: Double): TPdfPoint;
begin
  Result.X := Matrix.A * X + Matrix.C * Y + Matrix.E;
  Result.Y := Matrix.B * X + Matrix.D * Y + Matrix.F;
end;

function ApplyMatrixToVector(const Matrix: TPdfMatrix; X, Y: Double): TPdfPoint;
begin
  Result.X := Matrix.A * X + Matrix.C * Y;
  Result.Y := Matrix.B * X + Matrix.D * Y;
end;

function MatrixScale(const Matrix: TPdfMatrix): Double;
begin
  Result := Sqrt(Abs(Matrix.A * Matrix.D - Matrix.B * Matrix.C));
end;

function IsFiniteMatrix(const Matrix: TPdfMatrix): Boolean;
const
  Limit = 1e12;
begin
  Result := not (IsNan(Matrix.A) or IsNan(Matrix.B) or IsNan(Matrix.C) or IsNan(Matrix.D) or IsNan(Matrix.E) or
    IsNan(Matrix.F)) and (Abs(Matrix.A) < Limit) and (Abs(Matrix.B) < Limit) and (Abs(Matrix.C) < Limit) and
    (Abs(Matrix.D) < Limit) and (Abs(Matrix.E) < Limit) and (Abs(Matrix.F) < Limit);
end;

function PdfRectangle(X1, Y1, X2, Y2: Double): TPdfRectangle;
begin
  Result.Left := Min(X1, X2);
  Result.Right := Max(X1, X2);
  Result.Bottom := Min(Y1, Y2);
  Result.Top := Max(Y1, Y2);
end;

function RectangleWidth(const Rectangle: TPdfRectangle): Double;
begin
  Result := Rectangle.Right - Rectangle.Left;
end;

function RectangleHeight(const Rectangle: TPdfRectangle): Double;
begin
  Result := Rectangle.Top - Rectangle.Bottom;
end;

function IntersectRectangles(const First, Second: TPdfRectangle): TPdfRectangle;
begin
  Result.Left := Max(First.Left, Second.Left);
  Result.Bottom := Max(First.Bottom, Second.Bottom);
  Result.Right := Min(First.Right, Second.Right);
  Result.Top := Min(First.Top, Second.Top);
  if Result.Right < Result.Left then
    Result.Right := Result.Left;
  if Result.Top < Result.Bottom then
    Result.Top := Result.Bottom;
end;

function IsEmptyRectangle(const Rectangle: TPdfRectangle): Boolean;
begin
  Result := (Rectangle.Right <= Rectangle.Left) or (Rectangle.Top <= Rectangle.Bottom);
end;

function TransformRectangle(const Matrix: TPdfMatrix; const Rectangle: TPdfRectangle): TPdfRectangle;
var
  Corners: array[0..3] of TPdfPoint;
  Index: LongInt;
begin
  Corners[0] := ApplyMatrix(Matrix, Rectangle.Left, Rectangle.Bottom);
  Corners[1] := ApplyMatrix(Matrix, Rectangle.Right, Rectangle.Bottom);
  Corners[2] := ApplyMatrix(Matrix, Rectangle.Right, Rectangle.Top);
  Corners[3] := ApplyMatrix(Matrix, Rectangle.Left, Rectangle.Top);
  Result.Left := Corners[0].X;
  Result.Right := Corners[0].X;
  Result.Bottom := Corners[0].Y;
  Result.Top := Corners[0].Y;
  for Index := 1 to 3 do
  begin
    Result.Left := Min(Result.Left, Corners[Index].X);
    Result.Right := Max(Result.Right, Corners[Index].X);
    Result.Bottom := Min(Result.Bottom, Corners[Index].Y);
    Result.Top := Max(Result.Top, Corners[Index].Y);
  end;
end;

function PointInRectangle(const Rectangle: TPdfRectangle; X, Y: Double): Boolean;
begin
  Result := (X >= Rectangle.Left) and (X <= Rectangle.Right) and (Y >= Rectangle.Bottom) and (Y <= Rectangle.Top);
end;

end.
