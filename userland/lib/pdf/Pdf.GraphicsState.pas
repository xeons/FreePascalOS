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
  The graphics state (ISO 32000-1, 8.4): what q saves and Q restores.

  Colour spaces, fonts and patterns a state names belong to the
  renderer (it keeps them for the whole page), so states only point at
  them; the clip and the soft mask are masks shared between saved
  states by reference counts.
}
unit Pdf.GraphicsState;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Geometry,
  Pdf.Raster,
  Pdf.ColorSpaces,
  Pdf.Fonts;

type
  TPaintColor = record
    Space: TPdfColorSpace;
    Components: TColorComponents;
    { Pattern colour spaces: the pattern dictionary or stream (nil if none). }
    Pattern: TPdfObject;
  end;

  TPdfGraphicsState = class
  public
    Matrix: TPdfMatrix;
    Clip: TPdfMask;
    Fill: TPaintColor;
    Stroke: TPaintColor;
    LineWidth: Double;
    LineCap: LongInt;
    LineJoin: LongInt;
    MiterLimit: Double;
    Dash: array of Double;
    DashPhase: Double;
    FillAlpha: Double;
    StrokeAlpha: Double;
    BlendMode: TBlendMode;
    SoftMask: TPdfMask;
    { Text state (9.3). }
    CharacterSpacing: Double;
    WordSpacing: Double;
    HorizontalScaling: Double;
    Leading: Double;
    Font: TPdfFont;
    FontSize: Double;
    RenderMode: LongInt;
    Rise: Double;
    constructor Create(const DeviceMatrix: TPdfMatrix);
    destructor Destroy; override;
    function Copy: TPdfGraphicsState;
    procedure SetClip(Mask: TPdfMask);
    procedure SetSoftMask(Mask: TPdfMask);
  end;

function DeviceColor(Space: TPdfColorSpace): TPaintColor;
{ Premultiplied-opaque $FFRRGGBB of a colour. }
function PaintColorValue(const Color: TPaintColor): LongWord;
function AlphaByte(Alpha: Double): Byte;

implementation

function DeviceColor(Space: TPdfColorSpace): TPaintColor;
begin
  Result.Space := Space;
  Result.Pattern := nil;
  Space.InitialColor(Result.Components);
end;

function ChannelByte(Value: Double): LongWord; inline;
begin
  if not (Value > 0) then
    Result := 0
  else if Value >= 1 then
    Result := 255
  else
    Result := Round(Value * 255);
end;

function PaintColorValue(const Color: TPaintColor): LongWord;
var
  Rgb: TRgb;
begin
  if Color.Space = nil then
    Exit($FF000000);
  Rgb := Color.Space.ToRgb(Color.Components);
  Result := $FF000000 or (ChannelByte(Rgb.Red) shl 16) or (ChannelByte(Rgb.Green) shl 8) or ChannelByte(Rgb.Blue);
end;

function AlphaByte(Alpha: Double): Byte;
begin
  Result := ChannelByte(Alpha);
end;

constructor TPdfGraphicsState.Create(const DeviceMatrix: TPdfMatrix);
begin
  inherited Create;
  Matrix := DeviceMatrix;
  Fill := DeviceColor(DeviceGraySpace);
  Stroke := DeviceColor(DeviceGraySpace);
  LineWidth := 1;
  MiterLimit := 10;
  FillAlpha := 1;
  StrokeAlpha := 1;
  BlendMode := BlendNormal;
  HorizontalScaling := 1;
  FontSize := 0;
end;

destructor TPdfGraphicsState.Destroy;
begin
  ReleaseMask(Clip);
  ReleaseMask(SoftMask);
  inherited Destroy;
end;

function TPdfGraphicsState.Copy: TPdfGraphicsState;
begin
  Result := TPdfGraphicsState.Create(Matrix);
  Result.Clip := Clip.Share;
  Result.Fill := Fill;
  Result.Stroke := Stroke;
  Result.LineWidth := LineWidth;
  Result.LineCap := LineCap;
  Result.LineJoin := LineJoin;
  Result.MiterLimit := MiterLimit;
  Result.Dash := System.Copy(Dash);
  Result.DashPhase := DashPhase;
  Result.FillAlpha := FillAlpha;
  Result.StrokeAlpha := StrokeAlpha;
  Result.BlendMode := BlendMode;
  Result.SoftMask := SoftMask.Share;
  Result.CharacterSpacing := CharacterSpacing;
  Result.WordSpacing := WordSpacing;
  Result.HorizontalScaling := HorizontalScaling;
  Result.Leading := Leading;
  Result.Font := Font;
  Result.FontSize := FontSize;
  Result.RenderMode := RenderMode;
  Result.Rise := Rise;
end;

procedure TPdfGraphicsState.SetClip(Mask: TPdfMask);
begin
  ReleaseMask(Clip);
  Clip := Mask;
end;

procedure TPdfGraphicsState.SetSoftMask(Mask: TPdfMask);
begin
  ReleaseMask(SoftMask);
  SoftMask := Mask;
end;

end.
