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
  The colours of a shading (ISO 32000-1, 8.7.4.5): what a point's
  values become on the page. The values are either the colour space's
  components, or one parametric variable t that the shading's function
  turns into components.

  For a parameter the function is sampled once into a table of
  ColorTableSize opaque colours across the range t takes, and each point
  looks its colour up; components go through the colour space at every
  point (DeviceGray and DeviceRGB directly). Every colour is opaque
  $FFRRGGBB, so it is premultiplied already.
}
unit Pdf.Shadings.Colors;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.ColorSpaces,
  Pdf.Functions;

const
  ColorTableSize = 1024;

type
  TColorKind = (ColorKindGray, ColorKindRgb, ColorKindOther);

  { Neither the space nor the function belongs to the map. }
  TShadingColorMap = class
  private
    FColorSpace: TPdfColorSpace;
    FFunction: TPdfFunction;
    FKind: TColorKind;
    FValueCount: LongInt;
    FTableLow: Double;
    FTableHigh: Double;
    FTableScale: Double;
    FTable: array of LongWord;
    procedure BuildTable;
  public
    { ParameterFunction nil: values are components. Otherwise values are
      one parameter between Low and High (values beyond are clamped). }
    constructor Create(Space: TPdfColorSpace; ParameterFunction: TPdfFunction; Low, High: Double);
    function ColorOfParameter(Parameter: Double): LongWord;
    function ColorOfComponents(const Components: TColorComponents): LongWord;
    { The colour of ValueCount values at Values. }
    function ColorOfValues(Values: PDouble): LongWord;
    { The space's component count, or 1 with a function. }
    property ValueCount: LongInt read FValueCount;
    { Values are a parameter looked up in the table. }
    function UsesParameter: Boolean; inline;
  end;

function OpaqueColor(const Color: TRgb): LongWord;
{ The function's outputs at Inputs as an opaque colour of the space. }
function ColorOfFunction(Space: TPdfColorSpace; ColorFunction: TPdfFunction;
  const Inputs: TFunctionValues): LongWord;

implementation

uses
  Math;

function ChannelByte(Value: Double): LongWord; inline;
begin
  if IsNan(Value) or (Value <= 0) then
    Result := 0
  else if Value >= 1 then
    Result := 255
  else
    Result := Round(Value * 255);
end;

function OpaqueColor(const Color: TRgb): LongWord;
begin
  Result := $FF000000 or (ChannelByte(Color.Red) shl 16) or (ChannelByte(Color.Green) shl 8) or
    ChannelByte(Color.Blue);
end;

function KindOfSpace(Space: TPdfColorSpace): TColorKind;
begin
  if Space = DeviceGraySpace then
    Result := ColorKindGray
  else if Space = DeviceRgbSpace then
    Result := ColorKindRgb
  else
    Result := ColorKindOther;
end;

function SpaceColor(Space: TPdfColorSpace; Kind: TColorKind; const Components: TColorComponents): LongWord;
var
  Gray: LongWord;
  Clean: TColorComponents;
  Index: LongInt;
begin
  case Kind of
    ColorKindGray:
      begin
        Gray := ChannelByte(Components[0]);
        Result := $FF000000 or (Gray shl 16) or (Gray shl 8) or Gray;
      end;
    ColorKindRgb:
      Result := $FF000000 or (ChannelByte(Components[0]) shl 16) or (ChannelByte(Components[1]) shl 8) or
        ChannelByte(Components[2]);
  else
    begin
      Clean := Components;
      for Index := 0 to High(Clean) do
        if IsNan(Clean[Index]) or IsInfinite(Clean[Index]) then
          Clean[Index] := 0;
      Result := OpaqueColor(Space.ToRgb(Clean));
    end;
  end;
end;

function ColorOfFunction(Space: TPdfColorSpace; ColorFunction: TPdfFunction;
  const Inputs: TFunctionValues): LongWord;
var
  Outputs: TFunctionValues;
  Components: TColorComponents;
  Index: LongInt;
begin
  FillChar(Outputs, SizeOf(Outputs), 0);
  ColorFunction.Evaluate(Inputs, Outputs);
  FillChar(Components, SizeOf(Components), 0);
  for Index := 0 to Min(MaximumOutputs, MaximumComponents) - 1 do
    Components[Index] := Outputs[Index];
  Result := SpaceColor(Space, KindOfSpace(Space), Components);
end;

constructor TShadingColorMap.Create(Space: TPdfColorSpace; ParameterFunction: TPdfFunction; Low, High: Double);
begin
  inherited Create;
  FColorSpace := Space;
  FFunction := ParameterFunction;
  FKind := KindOfSpace(Space);
  if IsNan(Low) or IsInfinite(Low) then
    Low := 0;
  if IsNan(High) or IsInfinite(High) then
    High := 1;
  FTableLow := Low;
  FTableHigh := High;
  if FFunction = nil then
    FValueCount := Max(1, Min(Space.ComponentCount, MaximumComponents))
  else
  begin
    FValueCount := 1;
    BuildTable;
  end;
end;

procedure TShadingColorMap.BuildTable;
var
  Index: LongInt;
  Inputs: TFunctionValues;
begin
  SetLength(FTable, ColorTableSize);
  FillChar(Inputs, SizeOf(Inputs), 0);
  for Index := 0 to ColorTableSize - 1 do
  begin
    Inputs[0] := FTableLow + (FTableHigh - FTableLow) * Index / (ColorTableSize - 1);
    FTable[Index] := ColorOfFunction(FColorSpace, FFunction, Inputs);
  end;
  if FTableHigh = FTableLow then
    FTableScale := 0
  else
    FTableScale := (ColorTableSize - 1) / (FTableHigh - FTableLow);
end;

function TShadingColorMap.ColorOfParameter(Parameter: Double): LongWord;
var
  Position: Double;
begin
  if FTable = nil then
    Exit($FF000000);
  Position := (Parameter - FTableLow) * FTableScale;
  if IsNan(Position) or (Position <= 0) then
    Result := FTable[0]
  else if Position >= ColorTableSize - 1 then
    Result := FTable[ColorTableSize - 1]
  else
    Result := FTable[Round(Position)];
end;

function TShadingColorMap.UsesParameter: Boolean;
begin
  Result := FFunction <> nil;
end;

function TShadingColorMap.ColorOfComponents(const Components: TColorComponents): LongWord;
begin
  Result := SpaceColor(FColorSpace, FKind, Components);
end;

function TShadingColorMap.ColorOfValues(Values: PDouble): LongWord;
var
  Components: TColorComponents;
begin
  if FFunction <> nil then
    Exit(ColorOfParameter(Values^));
  FillChar(Components, SizeOf(Components), 0);
  Move(Values^, Components[0], FValueCount * SizeOf(Double));
  Result := SpaceColor(FColorSpace, FKind, Components);
end;

end.
