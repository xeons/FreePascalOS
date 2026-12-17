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
  The print dialog's picture of its copies: two copies of a three-page
  document as they come out, collated (1 2 3 and 1 2 3, two fanned
  stacks) or not (1 1, 2 2, 3 3: three stacks of two). The sheets are
  paper whatever the theme: white, with dark numbers.
}
unit Controls.CollatePicture;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base;

type
  TCollatePicture = class(TControl)
  private
    FCollated: Boolean;
    procedure SetCollated(Value: Boolean);
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    constructor Create(AParent: TControl); override;
    property Collated: Boolean read FCollated write SetCollated;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Font.Faces,
  Font.Text,
  Windowing.Theme,
  Windowing.Fonts,
  Windowing.Connection;

const
  SheetColor = TColor($FFFFFFFF);
  SheetEdge = TColor($FF707070);
  NumberColor = TColor($FF303030);

constructor TCollatePicture.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := False;
  FCollated := True;
end;

procedure TCollatePicture.SetCollated(Value: Boolean);
begin
  if FCollated = Value then
    Exit;
  FCollated := Value;
  Invalidate;
end;

{ A sheet with its top left at (Left, Top) and a number at its foot. }
procedure DrawSheet(var Canvas: TCanvas; Left, Top, Width, Height: LongInt; Number: LongInt);
var
  Sheet: TRectangle;
  Face: PFontFace;
  Text: string;
begin
  Sheet := MakeRectangle(Left, Top, Left + Width, Top + Height);
  FillRectangle(Canvas, OffsetRectangle(Sheet, 1, 1), WithAlpha(Theme.ShadowColor, 110));
  FillRectangle(Canvas, Sheet, SheetColor);
  DrawRectangleOutline(Canvas, Sheet, SheetEdge);
  Face := TextFace;
  if Face = nil then
    Exit;
  Text := IntToStr(Number);
  DrawText(Canvas, Face^, Left + Width - MeasureText(Face^, Text) - Scaled(3), Top + Height - Face^.Height - Scaled(2),
    Text, NumberColor);
end;

procedure TCollatePicture.Paint(var Canvas: TCanvas);
var
  SheetWidth, SheetHeight, Step, StackGap, Left, Top: LongInt;
  Stack, Sheet: LongInt;
begin
  SheetWidth := Scaled(20);
  SheetHeight := Scaled(26);
  Step := Scaled(6);
  StackGap := Scaled(10);
  Top := (RectangleHeight(PixelBounds) - SheetHeight - 2 * Step) div 2;
  if Top < 0 then
    Top := 0;
  Left := 0;
  if FCollated then
    { Two stacks, each 1 over 2 over 3 (the first page in front, drawn
      last). }
    for Stack := 0 to 1 do
    begin
      for Sheet := 2 downto 0 do
        DrawSheet(Canvas, Left + Sheet * Step, Top + Sheet * Step, SheetWidth, SheetHeight, Sheet + 1);
      Left := Left + SheetWidth + 2 * Step + StackGap;
    end
  else
    { Three stacks of two of the same page. }
    for Stack := 1 to 3 do
    begin
      for Sheet := 1 downto 0 do
        DrawSheet(Canvas, Left + Sheet * Step, Top + Sheet * Step, SheetWidth, SheetHeight, Stack);
      Left := Left + SheetWidth + Step + StackGap div 2;
    end;
end;

end.
