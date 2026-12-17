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
  Colour swatches and grids of them, as the colour dialog shows its
  basic and custom colours.

  A TColorSwatch is a colour in a frame (a rounded outlined box in an
  outlined theme, a sunken one in the others), ringed when it is the
  one chosen. A swatch in a grid takes the focus: a click or Space
  chooses it (OnClick), the arrow keys move to the next swatch in the
  grid (TSwatchGrid), a double click is OnDoubleClick.

  A TSwatchGrid lays Count swatches out in rows of Columns on a parent
  and says which one is chosen.
}
unit Controls.ColorSwatches;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Controls.Base;

type
  TColorSwatch = class;
  { A swatch's arrow key: move by DeltaColumn, DeltaRow. }
  TSwatchArrowEvent = procedure(Sender: TColorSwatch; DeltaColumn, DeltaRow: LongInt) of object;

  TColorSwatch = class(TControl)
  private
    FColor: TColor;
    FChosen: Boolean;
    FOnArrow: TSwatchArrowEvent;
    procedure SetColor(Value: TColor);
    procedure SetChosen(Value: Boolean);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure FocusChanged; override;
  public
    property Color: TColor read FColor write SetColor;
    property Chosen: Boolean read FChosen write SetChosen;
    { Set for a swatch in a grid (which then takes the focus). }
    property OnArrow: TSwatchArrowEvent read FOnArrow write FOnArrow;
  end;

  TSwatchGrid = class
  private
    FSwatches: array of TColorSwatch;
    FColumns: LongInt;
    FChosenIndex: LongInt;
    FOnChoose: TControlEvent;
    FOnDoubleClick: TPointerEvent;
    procedure SwatchClicked(Sender: TControl);
    procedure SwatchArrow(Sender: TColorSwatch; DeltaColumn, DeltaRow: LongInt);
    procedure SwatchDoubleClicked(Sender: TControl; X, Y: LongInt; Button: LongWord);
    function GetSwatch(Index: LongInt): TColorSwatch;
    function GetCount: LongInt;
    procedure SetChosenIndex(Value: LongInt);
  public
    { Count swatches Width x Height, Step apart across and StepDown
      apart down, from (Left, Top) of Parent, logical units. }
    constructor Create(Parent: TControl; Count, Columns, Left, Top, Width, Height, Step, StepDown: LongInt);
    { Marks the swatches of Color as chosen (none if no swatch has it);
      the chosen index stays the first of them, or -1. }
    procedure MarkColor(Color: TColor);
    property Swatches[Index: LongInt]: TColorSwatch read GetSwatch; default;
    property Count: LongInt read GetCount;
    { The swatch chosen last by the user or the program, -1: none. }
    property ChosenIndex: LongInt read FChosenIndex write SetChosenIndex;
    { A swatch was clicked, or chosen with the keyboard (Sender: it; its
      Tag is its index). }
    property OnChoose: TControlEvent read FOnChoose write FOnChoose;
    property OnDoubleClick: TPointerEvent read FOnDoubleClick write FOnDoubleClick;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Rectangles,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Painting,
  Controls.OutlinedParts;

{ --- TColorSwatch ---------------------------------------------------------- }

procedure TColorSwatch.SetColor(Value: TColor);
begin
  if FColor = Value then
    Exit;
  FColor := Value;
  Invalidate;
end;

procedure TColorSwatch.SetChosen(Value: Boolean);
begin
  if FChosen = Value then
    Exit;
  FChosen := Value;
  Invalidate;
end;

procedure TColorSwatch.FocusChanged;
begin
  inherited FocusChanged;
  Invalidate;
end;

procedure TColorSwatch.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Inner: TRectangle;
  Ring: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  { Room for the ring and the focus outside the colour. }
  Ring := Scaled(2);
  if Theme.OutlinedLook then
  begin
    Inner := InflateRectangle(Box, -Ring);
    DrawOutlinedBox(Canvas, Inner, ControlRadius div 2, WithAlpha(FColor, 255), Theme.Outline);
    if FChosen then
      DrawRoundedOutline(Canvas, Box, ControlRadius div 2 + Ring, Ring, Theme.FaceText);
    if Focused then
      DrawRoundedOutline(Canvas, InflateRectangle(Inner, -OutlineWidth - Scaled(1)), 0, Scaled(1), Theme.FocusRing);
  end
  else
  begin
    DrawSunkenBevel(Canvas, Box);
    FillRectangle(Canvas, InflateRectangle(Box, -2), WithAlpha(FColor, 255));
    { The chosen one is ringed in the face text colour, a pixel outside
      the colour, so it shows whatever the colour is. }
    if FChosen then
      DrawRectangleOutline(Canvas, Box, Theme.FaceText);
    if Focused then
      DrawRectangleOutline(Canvas, InflateRectangle(Box, -2), Theme.FaceText);
  end;
end;

procedure TColorSwatch.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button = ButtonLeft then
    Click;
end;

function TColorSwatch.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  if Assigned(FOnArrow) then
    case Code of
      KeyArrowLeft: FOnArrow(Self, -1, 0);
      KeyArrowRight: FOnArrow(Self, 1, 0);
      KeyArrowUp: FOnArrow(Self, 0, -1);
      KeyArrowDown: FOnArrow(Self, 0, 1);
      KeySpace: Click;
    else
      Result := inherited KeyDown(Code, Character, Modifiers);
    end
  else
    Result := inherited KeyDown(Code, Character, Modifiers);
end;

{ --- TSwatchGrid ----------------------------------------------------------- }

constructor TSwatchGrid.Create(Parent: TControl; Count, Columns, Left, Top, Width, Height, Step, StepDown: LongInt);
var
  Index: LongInt;
begin
  inherited Create;
  FColumns := Columns;
  FChosenIndex := -1;
  SetLength(FSwatches, Count);
  for Index := 0 to Count - 1 do
  begin
    FSwatches[Index] := TColorSwatch.Create(Parent);
    FSwatches[Index].Tag := Index;
    FSwatches[Index].CanFocus := True;
    FSwatches[Index].SetBounds(Left + (Index mod Columns) * Step, Top + (Index div Columns) * StepDown, Width,
      Height);
    FSwatches[Index].OnClick := @SwatchClicked;
    FSwatches[Index].OnArrow := @SwatchArrow;
    FSwatches[Index].OnDoubleClick := @SwatchDoubleClicked;
  end;
end;

function TSwatchGrid.GetSwatch(Index: LongInt): TColorSwatch;
begin
  Result := FSwatches[Index];
end;

function TSwatchGrid.GetCount: LongInt;
begin
  Result := Length(FSwatches);
end;

procedure TSwatchGrid.SetChosenIndex(Value: LongInt);
var
  Index: LongInt;
begin
  if (Value < -1) or (Value >= Length(FSwatches)) then
    Value := -1;
  FChosenIndex := Value;
  for Index := 0 to High(FSwatches) do
    FSwatches[Index].Chosen := Index = Value;
end;

procedure TSwatchGrid.MarkColor(Color: TColor);
var
  Index: LongInt;
begin
  Color := WithAlpha(Color, 255);
  FChosenIndex := -1;
  for Index := 0 to High(FSwatches) do
  begin
    FSwatches[Index].Chosen := WithAlpha(FSwatches[Index].Color, 255) = Color;
    if FSwatches[Index].Chosen and (FChosenIndex < 0) then
      FChosenIndex := Index;
  end;
end;

procedure TSwatchGrid.SwatchClicked(Sender: TControl);
begin
  SetChosenIndex(Sender.Tag);
  if Assigned(FOnChoose) then
    FOnChoose(Sender);
end;

procedure TSwatchGrid.SwatchArrow(Sender: TColorSwatch; DeltaColumn, DeltaRow: LongInt);
var
  Column, Row, Rows: LongInt;
  Target: LongInt;
begin
  Rows := (Length(FSwatches) + FColumns - 1) div FColumns;
  Column := Sender.Tag mod FColumns + DeltaColumn;
  Row := Sender.Tag div FColumns + DeltaRow;
  { Round the edges, as the arrows go round a grid. }
  if Column < 0 then
    Column := FColumns - 1
  else if Column >= FColumns then
    Column := 0;
  if Row < 0 then
    Row := Rows - 1
  else if Row >= Rows then
    Row := 0;
  Target := Row * FColumns + Column;
  if Target >= Length(FSwatches) then
    Exit;
  FSwatches[Target].SetFocus;
  SwatchClicked(FSwatches[Target]);
end;

procedure TSwatchGrid.SwatchDoubleClicked(Sender: TControl; X, Y: LongInt; Button: LongWord);
begin
  if Assigned(FOnDoubleClick) then
    FOnDoubleClick(Sender, X, Y, Button);
end;

end.
