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
  What a box is laid out with: the containing block's size, how its
  width is found (filling the containing block, shrink-to-fit, or given
  by a flex, grid or table container), the block formatting context's
  floats with the box's offset in it, and the lists the absolutely
  positioned and fixed boxes met on the way are put on (laid out once
  their containing block's size is known).
}
unit Web.Layout.Context;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Floats;

type
  TWidthMode = (
    { A block-level box in normal flow: fill the containing block. }
    wmStretch,
    { Floats, inline-blocks, absolutely positioned boxes with auto width. }
    wmShrinkToFit,
    { The border box width is given (FixedWidth). }
    wmFixed);

  TPositionedList = class
  public
    Boxes: array of TLayoutBox;
    Count: Integer;
    procedure Add(Box: TLayoutBox);
    procedure Clear;
  end;

  TLayoutInput = record
    { The containing block's content width and height (Indefinite = -1). }
    AvailableWidth: Single;
    ContainingHeight: Single;
    WidthMode: TWidthMode;
    FixedWidth: Single;
    { A border box height given from outside (flex, grid, tables), -1 none. }
    FixedHeight: Single;
    { The block formatting context the box is in, and the box's border
      box origin in its coordinates. }
    Floats: TFloatContext;
    BfcX, BfcY: Single;
    { Absolutely positioned boxes go to Positioned (their containing
      block's list), fixed ones to FixedBoxes (the viewport's). }
    Positioned: TPositionedList;
    FixedBoxes: TPositionedList;
    ViewportWidth, ViewportHeight: Single;
  end;

{ A box laid out for the same input before is laid out the same: the
  same width (and how it is found) and given height; the containing
  block's height counts only when the box's own sizes are percentages
  of it (its children's percentages resolve against its own content
  height, not that). }
function SameLayoutInput(Box: TLayoutBox; const Input: TLayoutInput): Boolean;
procedure RememberLayoutInput(Box: TLayoutBox; const Input: TLayoutInput);
{ The same for the box's last measuring layout (Web.Layout.Dispatch's
  MeasureBox). }
function SameMeasureInput(Box: TLayoutBox; const Input: TLayoutInput): Boolean;
procedure RememberMeasureInput(Box: TLayoutBox; const Input: TLayoutInput);
{ The width part of the key an input is remembered by. }
function InputKey(const Input: TLayoutInput): Single;
{ The box's own height, min or max height, vertical offsets or flex
  basis are percentages of its containing block's height. }
function OwnSizeUsesContainingHeight(Box: TLayoutBox): Boolean;

implementation

uses
  Css.ComputedStyle, Css.PropertyIds, Web.Layout.Values;

procedure TPositionedList.Add(Box: TLayoutBox);
begin
  if Count >= Length(Boxes) then
    SetLength(Boxes, Count * 2 + 4);
  Boxes[Count] := Box;
  Inc(Count);
end;

procedure TPositionedList.Clear;
begin
  Count := 0;
end;

function InputKey(const Input: TLayoutInput): Single;
begin
  case Input.WidthMode of
    wmFixed: Result := 100000 + Input.FixedWidth;
    wmShrinkToFit: Result := -100000 - Input.AvailableWidth;
  else
    Result := Input.AvailableWidth;
  end;
end;

function OwnSizeUsesContainingHeight(Box: TLayoutBox): Boolean;
var
  Style: TCssComputedStyle;
begin
  Style := Box.Style;
  if Style = nil then
    Exit(False);
  Result := HasPercentage(Style, cpHeight) or HasPercentage(Style, cpMinHeight) or
    HasPercentage(Style, cpMaxHeight) or HasPercentage(Style, cpTop) or HasPercentage(Style, cpBottom) or
    HasPercentage(Style, cpFlexBasis);
end;

function SameContainingHeight(Box: TLayoutBox; Kept, Given: Single): Boolean;
begin
  Result := (Kept = Given) or not OwnSizeUsesContainingHeight(Box);
end;

function SameLayoutInput(Box: TLayoutBox; const Input: TLayoutInput): Boolean;
begin
  Result := (Box.LastAvailableWidth = InputKey(Input)) and (Box.LastFixedHeight = Input.FixedHeight) and
    SameContainingHeight(Box, Box.LastContainingHeight, Input.ContainingHeight);
end;

procedure RememberLayoutInput(Box: TLayoutBox; const Input: TLayoutInput);
begin
  Box.LastAvailableWidth := InputKey(Input);
  Box.LastFixedHeight := Input.FixedHeight;
  Box.LastContainingHeight := Input.ContainingHeight;
end;

function SameMeasureInput(Box: TLayoutBox; const Input: TLayoutInput): Boolean;
begin
  Result := (Box.MeasuredInputWidth = InputKey(Input)) and (Box.MeasuredFixedHeight = Input.FixedHeight) and
    SameContainingHeight(Box, Box.MeasuredContainingHeight, Input.ContainingHeight);
end;

procedure RememberMeasureInput(Box: TLayoutBox; const Input: TLayoutInput);
begin
  Box.MeasuredInputWidth := InputKey(Input);
  Box.MeasuredFixedHeight := Input.FixedHeight;
  Box.MeasuredContainingHeight := Input.ContainingHeight;
end;

end.
