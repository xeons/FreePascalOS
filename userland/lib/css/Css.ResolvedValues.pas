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
  Resolved values (CSSOM): what getComputedStyle reports for a longhand
  where that is not the computed value as libcss keeps it. Colors that
  are currentcolor (or auto for caret-color and outline-color) are the
  color; a number line-height is px; font-stretch keywords are
  percentages; times are seconds; position keywords are percentages; a
  one-value background-size is "x auto"; transform functions are one
  matrix() or matrix3d() (when no percentage needs the box); rotate is
  in degrees and scale percentages numbers. The host's layout answers
  the values that need boxes (widths, heights, insets) itself.
}
unit Css.ResolvedValues;

{$mode objfpc}
{$H+}

interface

uses
  Css.PropertyIds, Css.ComputedValues, Css.Colors;

{ The resolved text of a longhand's computed value, or '' when it is the
  computed value's serialization. CurrentColor and FontSize are the
  element's. }
function ResolvedText(Id: TCssPropertyId; const Value: TCssComputedValue; const CurrentColor: TCssColor;
  FontSize: Double): string;
{ transform functions as one matrix (px lengths, absolute angles); ''
  when one cannot be made without the box. }
function TransformMatrixText(List: TObject): string;

implementation

uses
  SysUtils, Math, Css.Values, Css.Keywords, Css.Units, Css.Serialization;

type
  TMatrix = array[0..3, 0..3] of Double;

function Identity: TMatrix;
var
  Row: Integer;
begin
  Result := Default(TMatrix);
  for Row := 0 to 3 do
    Result[Row, Row] := 1;
end;

{ A then B (the point is multiplied by B first): A x B. }
function Multiply(const A, B: TMatrix): TMatrix;
var
  Row, Column, Index: Integer;
  Sum: Double;
begin
  for Row := 0 to 3 do
    for Column := 0 to 3 do
    begin
      Sum := 0;
      for Index := 0 to 3 do
        Sum := Sum + A[Row, Index] * B[Index, Column];
      Result[Row, Column] := Sum;
    end;
end;

{ A length argument in px; False for percentages and unresolved calc(). }
function LengthOf(Value: TCssValue; out Pixels: Double): Boolean;
begin
  Result := True;
  Pixels := 0;
  case Value.Kind of
    vkNumber, vkInteger: Pixels := Value.Number;
    vkDimension:
      if UnitCategory(Value.UnitValue) = ucLength then
      begin
        if Value.UnitValue = cuPx then
          Pixels := Value.Number
        else if CanonicalFactor(Value.UnitValue) <> 0 then
          Pixels := Value.Number * CanonicalFactor(Value.UnitValue)
        else
          Result := False;
      end
      else
        Result := False;
  else
    Result := False;
  end;
end;

function NumberOf(Value: TCssValue; out Number: Double): Boolean;
begin
  Result := True;
  case Value.Kind of
    vkNumber, vkInteger: Number := Value.Number;
    vkPercentage: Number := Value.Number / 100;
  else
    Result := False;
  end;
end;

{ An angle in radians. }
function AngleOf(Value: TCssValue; out Radians: Double): Boolean;
begin
  Result := True;
  if (Value.Kind = vkDimension) and (UnitCategory(Value.UnitValue) = ucAngle) then
    Radians := DegToRad(Value.Number * CanonicalFactor(Value.UnitValue))
  else if Value.IsZero then
    Radians := 0
  else
    Result := False;
end;

function FunctionMatrix(Item: TCssValue; out Matrix: TMatrix; out Is3D: Boolean): Boolean;
var
  Name: string;
  Count, Index: Integer;
  Values: array[0..15] of Double;
  X, Y, Z, Angle, Length, Sine, Cosine, Factor: Double;
begin
  Result := False;
  Is3D := False;
  Matrix := Identity;
  if Item.Kind <> vkFunction then
    Exit;
  Name := LowerCase(Item.Text);
  Count := Item.Count;
  if (Name = 'translate') or (Name = 'translatex') or (Name = 'translatey') or (Name = 'translatez') or
    (Name = 'translate3d') then
  begin
    X := 0;
    Y := 0;
    Z := 0;
    if (Count < 1) or (Count > 3) then
      Exit;
    if Name = 'translatey' then
    begin
      if not LengthOf(Item.Items[0], Y) then Exit;
    end
    else if Name = 'translatez' then
    begin
      if not LengthOf(Item.Items[0], Z) then Exit;
      Is3D := True;
    end
    else
    begin
      if not LengthOf(Item.Items[0], X) then Exit;
      if (Count > 1) and not LengthOf(Item.Items[1], Y) then Exit;
      if Count > 2 then
      begin
        if not LengthOf(Item.Items[2], Z) then Exit;
        Is3D := True;
      end;
    end;
    Matrix[0, 3] := X;
    Matrix[1, 3] := Y;
    Matrix[2, 3] := Z;
  end
  else if (Name = 'scale') or (Name = 'scalex') or (Name = 'scaley') or (Name = 'scalez') or (Name = 'scale3d') then
  begin
    X := 1;
    Y := 1;
    Z := 1;
    if (Count < 1) or (Count > 3) then
      Exit;
    if Name = 'scaley' then
    begin
      if not NumberOf(Item.Items[0], Y) then Exit;
    end
    else if Name = 'scalez' then
    begin
      if not NumberOf(Item.Items[0], Z) then Exit;
      Is3D := True;
    end
    else
    begin
      if not NumberOf(Item.Items[0], X) then Exit;
      Y := X;
      if (Count > 1) and not NumberOf(Item.Items[1], Y) then Exit;
      if Count > 2 then
      begin
        if not NumberOf(Item.Items[2], Z) then Exit;
        Is3D := True;
      end;
    end;
    Matrix[0, 0] := X;
    Matrix[1, 1] := Y;
    Matrix[2, 2] := Z;
  end
  else if (Name = 'rotate') or (Name = 'rotatez') then
  begin
    if (Count <> 1) or not AngleOf(Item.Items[0], Angle) then
      Exit;
    Matrix[0, 0] := Cos(Angle);
    Matrix[0, 1] := -Sin(Angle);
    Matrix[1, 0] := Sin(Angle);
    Matrix[1, 1] := Cos(Angle);
    Is3D := Name = 'rotatez';
  end
  else if (Name = 'rotatex') or (Name = 'rotatey') or (Name = 'rotate3d') then
  begin
    if Name = 'rotate3d' then
    begin
      if (Count <> 4) or not NumberOf(Item.Items[0], X) or not NumberOf(Item.Items[1], Y) or
        not NumberOf(Item.Items[2], Z) or not AngleOf(Item.Items[3], Angle) then
        Exit;
    end
    else
    begin
      if (Count <> 1) or not AngleOf(Item.Items[0], Angle) then
        Exit;
      X := Ord(Name = 'rotatex');
      Y := Ord(Name = 'rotatey');
      Z := 0;
    end;
    Length := Sqrt(X * X + Y * Y + Z * Z);
    if Length = 0 then
      Exit(True);
    X := X / Length;
    Y := Y / Length;
    Z := Z / Length;
    Sine := Sin(Angle);
    Cosine := Cos(Angle);
    Factor := 1 - Cosine;
    Matrix[0, 0] := Cosine + X * X * Factor;
    Matrix[0, 1] := X * Y * Factor - Z * Sine;
    Matrix[0, 2] := X * Z * Factor + Y * Sine;
    Matrix[1, 0] := Y * X * Factor + Z * Sine;
    Matrix[1, 1] := Cosine + Y * Y * Factor;
    Matrix[1, 2] := Y * Z * Factor - X * Sine;
    Matrix[2, 0] := Z * X * Factor - Y * Sine;
    Matrix[2, 1] := Z * Y * Factor + X * Sine;
    Matrix[2, 2] := Cosine + Z * Z * Factor;
    Is3D := True;
  end
  else if (Name = 'skew') or (Name = 'skewx') or (Name = 'skewy') then
  begin
    X := 0;
    Y := 0;
    if (Count < 1) or (Count > 2) then
      Exit;
    if Name = 'skewy' then
    begin
      if not AngleOf(Item.Items[0], Y) then Exit;
    end
    else
    begin
      if not AngleOf(Item.Items[0], X) then Exit;
      if (Count > 1) and not AngleOf(Item.Items[1], Y) then Exit;
    end;
    Matrix[0, 1] := Tan(X);
    Matrix[1, 0] := Tan(Y);
  end
  else if Name = 'matrix' then
  begin
    if Count <> 6 then
      Exit;
    for Index := 0 to 5 do
      if not NumberOf(Item.Items[Index], Values[Index]) then
        Exit;
    Matrix[0, 0] := Values[0];
    Matrix[1, 0] := Values[1];
    Matrix[0, 1] := Values[2];
    Matrix[1, 1] := Values[3];
    Matrix[0, 3] := Values[4];
    Matrix[1, 3] := Values[5];
  end
  else if Name = 'matrix3d' then
  begin
    if Count <> 16 then
      Exit;
    for Index := 0 to 15 do
      if not NumberOf(Item.Items[Index], Values[Index]) then
        Exit;
    { Column-major. }
    for Index := 0 to 15 do
      Matrix[Index mod 4, Index div 4] := Values[Index];
    Is3D := True;
  end
  else if Name = 'perspective' then
  begin
    if Count <> 1 then
      Exit;
    if Item.Items[0].IsKeyword(kwNone) then
      Exit(True);
    if not LengthOf(Item.Items[0], Length) then
      Exit;
    if Length < 1 then
      Length := 1;
    Matrix[3, 2] := -1 / Length;
    Is3D := True;
  end
  else
    Exit;
  Result := True;
end;

function Number6(Value: Double): string;
begin
  if Abs(Value) < 5E-7 then
    Value := 0;
  Result := SerializeNumber(Value);
end;

function TransformMatrixText(List: TObject): string;
var
  Value: TCssValue;
  Total, Step: TMatrix;
  Index, Row, Column: Integer;
  Is3D, StepIs3D: Boolean;
begin
  Result := '';
  Value := TCssValue(List);
  if Value = nil then
    Exit;
  Total := Identity;
  Is3D := False;
  if Value.Kind = vkFunction then
  begin
    if not FunctionMatrix(Value, Total, Is3D) then
      Exit;
  end
  else if Value.Kind = vkList then
    for Index := 0 to Value.Count - 1 do
    begin
      if not FunctionMatrix(Value.Items[Index], Step, StepIs3D) then
        Exit;
      Total := Multiply(Total, Step);
      Is3D := Is3D or StepIs3D;
    end
  else
    Exit;
  { A 3D function can still give a 2D matrix. }
  if Is3D then
    Is3D := (Total[0, 2] <> 0) or (Total[1, 2] <> 0) or (Total[2, 0] <> 0) or (Total[2, 1] <> 0) or
      (Total[2, 2] <> 1) or (Total[2, 3] <> 0) or (Total[3, 0] <> 0) or (Total[3, 1] <> 0) or
      (Total[3, 2] <> 0) or (Total[3, 3] <> 1);
  if not Is3D then
    Exit('matrix(' + Number6(Total[0, 0]) + ', ' + Number6(Total[1, 0]) + ', ' + Number6(Total[0, 1]) + ', ' +
      Number6(Total[1, 1]) + ', ' + Number6(Total[0, 3]) + ', ' + Number6(Total[1, 3]) + ')');
  Result := 'matrix3d(';
  for Column := 0 to 3 do
    for Row := 0 to 3 do
    begin
      Result := Result + Number6(Total[Row, Column]);
      if (Row < 3) or (Column < 3) then
        Result := Result + ', ';
    end;
  Result := Result + ')';
end;

{ ---- other values ---- }

{ Times in seconds, in any list. }
function SecondsText(Value: TCssValue): string;
var
  Index: Integer;
begin
  if (Value.Kind = vkDimension) and (Value.UnitValue = cuMs) then
    Exit(SerializeNumber(Value.Number / 1000) + 's');
  if Value.IsKeyword(kwAuto) then
    Exit('0s');
  if Value.Kind = vkList then
  begin
    Result := '';
    for Index := 0 to Value.Count - 1 do
    begin
      if Index > 0 then
        if Value.Separator = lsComma then
          Result := Result + ', '
        else
          Result := Result + ' ';
      Result := Result + SecondsText(Value.Items[Index]);
    end;
    Exit;
  end;
  Result := Value.Serialize;
end;

function KeywordPercent(Keyword: TCssKeyword; out Percent: string): Boolean;
begin
  Result := True;
  case Keyword of
    kwLeft, kwTop: Percent := '0%';
    kwCenter: Percent := '50%';
    kwRight, kwBottom: Percent := '100%';
  else
    Result := False;
  end;
end;

{ One position component: a keyword as a percentage, "right 10px" as
  calc(100% - 10px). }
function PositionComponentText(Value: TCssValue): string;
var
  Percent, Offset: string;
begin
  if (Value.Kind = vkKeyword) and KeywordPercent(Value.Keyword, Percent) then
    Exit(Percent);
  if (Value.Kind = vkList) and (Value.Separator = lsSpace) and (Value.Count = 2) and
    (Value.Items[0].Kind = vkKeyword) then
  begin
    Offset := Value.Items[1].Serialize;
    case Value.Items[0].Keyword of
      kwLeft, kwTop: Exit(Offset);
      kwRight, kwBottom:
        if Value.Items[1].IsZero then
          Exit('100%')
        else if Value.Items[1].Kind = vkPercentage then
          Exit(SerializeNumber(100 - Value.Items[1].Number) + '%')
        else
          Exit('calc(100% - ' + Offset + ')');
    end;
  end;
  Result := Value.Serialize;
end;

{ A layered list of position components (background-position-x). }
function PositionLayersText(Value: TCssValue): string;
var
  Index: Integer;
begin
  if (Value.Kind = vkList) and (Value.Separator = lsComma) then
  begin
    Result := '';
    for Index := 0 to Value.Count - 1 do
    begin
      if Index > 0 then
        Result := Result + ', ';
      Result := Result + PositionComponentText(Value.Items[Index]);
    end;
  end
  else
    Result := PositionComponentText(Value);
end;

{ A whole position (object-position, transform-origin): its components
  written as x y [z]. }
function PositionText(Value: TCssValue): string;
var
  Index: Integer;
begin
  if (Value.Kind = vkList) and (Value.Separator = lsSpace) then
  begin
    Result := '';
    for Index := 0 to Value.Count - 1 do
    begin
      if Index > 0 then
        Result := Result + ' ';
      Result := Result + PositionComponentText(Value.Items[Index]);
    end;
  end
  else
    Result := PositionComponentText(Value);
end;

{ background-size: one length-percentage is "x auto". }
function SizeLayersText(Value: TCssValue): string;
var
  Index: Integer;
begin
  if (Value.Kind = vkList) and (Value.Separator = lsComma) then
  begin
    Result := '';
    for Index := 0 to Value.Count - 1 do
    begin
      if Index > 0 then
        Result := Result + ', ';
      Result := Result + SizeLayersText(Value.Items[Index]);
    end;
    Exit;
  end;
  Result := Value.Serialize;
  if Value.Kind in [vkNumber, vkDimension, vkPercentage, vkCalc] then
    Result := Result + ' auto';
end;

{ SVG lengths given as numbers, in px, comma separated. }
function PixelListText(Value: TCssValue): string;
var
  Index: Integer;
begin
  if Value.Kind in [vkNumber, vkInteger] then
    Exit(SerializeNumber(Value.Number) + 'px');
  if Value.Kind <> vkList then
    Exit(Value.Serialize);
  Result := '';
  for Index := 0 to Value.Count - 1 do
  begin
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + PixelListText(Value.Items[Index]);
  end;
end;

function StretchPercent(Keyword: TCssKeyword): string;
begin
  case Keyword of
    kwUltraCondensed: Result := '50%';
    kwExtraCondensed: Result := '62.5%';
    kwCondensed: Result := '75%';
    kwSemiCondensed: Result := '87.5%';
    kwNormal: Result := '100%';
    kwSemiExpanded: Result := '112.5%';
    kwExpanded: Result := '125%';
    kwExtraExpanded: Result := '150%';
    kwUltraExpanded: Result := '200%';
  else
    Result := '';
  end;
end;

function ResolvedText(Id: TCssPropertyId; const Value: TCssComputedValue; const CurrentColor: TCssColor;
  FontSize: Double): string;
var
  Data: TCssValue;
begin
  Result := '';
  if Value.Kind = cvCurrentColor then
    Exit(SerializeComputed(ComputedColor(CurrentColor)));
  Data := nil;
  if Value.Kind in [cvValue, cvCalc] then
    Data := Value.Data;
  case Id of
    cpCaretColor, cpOutlineColor:
      if IsComputedKeyword(Value, kwAuto) then
        Result := SerializeComputed(ComputedColor(CurrentColor));
    cpLineHeight:
      if Value.Kind = cvNumber then
        Result := SerializeNumber(Value.Number * FontSize) + 'px';
    cpFontStretch:
      if Value.Kind = cvKeyword then
        Result := StretchPercent(TCssKeyword(Value.Keyword));
    cpTransitionDuration, cpTransitionDelay, cpAnimationDuration, cpAnimationDelay:
      if Data <> nil then
        Result := SecondsText(Data)
      else if IsComputedKeyword(Value, kwAuto) then
        Result := '0s';
    cpBackgroundPositionX, cpBackgroundPositionY, cpMaskPositionX, cpMaskPositionY:
      if Data <> nil then
        Result := PositionLayersText(Data)
      else if Value.Kind = cvKeyword then
        KeywordPercent(TCssKeyword(Value.Keyword), Result);
    cpObjectPosition, cpTransformOrigin, cpPerspectiveOrigin:
      if Data <> nil then
        Result := PositionText(Data);
    cpOffsetPosition, cpOffsetAnchor:
      if (Data <> nil) and (Data.Kind <> vkKeyword) then
        Result := PositionText(Data);
    cpBackgroundSize, cpMaskSize:
      if Data <> nil then
        Result := SizeLayersText(Data)
      else if Value.Kind in [cvLength, cvPercentage, cvLengthPercentage] then
        Result := SerializeComputed(Value) + ' auto';
    cpTransform:
      if Data <> nil then
        Result := TransformMatrixText(Data);
    cpRotate:
      if (Data <> nil) and (Data.Kind = vkDimension) and (UnitCategory(Data.UnitValue) = ucAngle) and
        (Data.UnitValue <> cuDeg) then
        Result := SerializeNumber(Data.Number * CanonicalFactor(Data.UnitValue)) + 'deg';
    cpLetterSpacing:
      if (Value.Kind = cvLength) and (Value.Number = 0) then
        Result := 'normal';
    cpStrokeWidth, cpStrokeDashoffset:
      if Value.Kind in [cvNumber, cvInteger] then
        Result := SerializeNumber(Value.Number) + 'px';
    cpStrokeDasharray:
      if Data <> nil then
        Result := PixelListText(Data);
    cpScale:
      if Value.Kind = cvPercentage then
        Result := SerializeNumber(Value.Percent / 100);
  end;
end;

end.
