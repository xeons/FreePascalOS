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
  A fieldset's rendered legend (HTML 15.3.12): the first legend child
  that is neither floated nor absolutely positioned. It is not in the
  fieldset's flow: it is sized to its content (no wider than the
  fieldset's content box) and placed over the block-start border at the
  content box's left (its margins added; its align attribute, auto
  margins or an rtl fieldset centre it or put it at the right), centred
  on that border when
  thinner than it. A legend taller than the border pushes the content
  down: the fieldset's top padding grows by the difference, and the
  border and background are drawn from the legend's middle, the border
  broken where the legend is (Web.Paint.Builder).
}
unit Web.Layout.Fieldset;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context;

{ The fieldset Box's rendered legend; nil when Box is not a fieldset or
  has none. }
function RenderedLegendOf(Box: TLayoutBox): TLayoutBox;
{ Lays out the legend (Box's width known) and makes room for it above
  the content. }
procedure LayOutLegend(Box, Legend: TLayoutBox; const Input: TLayoutInput);
{ Places the laid out legend in the fieldset. }
procedure PlaceLegend(Box, Legend: TLayoutBox);
{ How far below the border box's top the fieldset's border and
  background start (half the legend's excess over the top border). }
function LegendBorderShift(Box, Legend: TLayoutBox): Single;

implementation

uses
  Math, SysUtils, Css.ComputedValues, Css.PropertyIds, Css.Keywords, Web.Dom, Web.Atoms, Web.Layout.Values,
  Web.Layout.Dispatch;

function IsHtmlElementBox(Box: TLayoutBox; Name: TAtom): Boolean;
begin
  Result := (Box.Node <> nil) and Box.Node.IsElement and TElement(Box.Node).IsHtmlElement(Name);
end;

function RenderedLegendOf(Box: TLayoutBox): TLayoutBox;
begin
  Result := nil;
  if (bfAnonymous in Box.Flags) or not IsHtmlElementBox(Box, AtomFieldset) then
    Exit;
  Result := Box.FirstChild;
  while Result <> nil do
  begin
    if IsHtmlElementBox(Result, AtomLegend) and not Result.IsFloating and not Result.IsAbsolutelyPositioned and
       not (bfInlineLevel in Result.Flags) then
      Exit;
    Result := Result.NextSibling;
  end;
end;

function LegendBorderShift(Box, Legend: TLayoutBox): Single;
begin
  Result := Max(0, (Legend.MarginBoxHeight - Box.Border[sideTop]) / 2);
end;

procedure LayOutLegend(Box, Legend: TLayoutBox; const Input: TLayoutInput);
var
  ChildInput: TLayoutInput;
begin
  ChildInput := MakeChildInput(Input, Box.ContentWidth, Indefinite, wmShrinkToFit);
  ChildInput.Floats := nil;
  LayoutBox(Legend, ChildInput);
  Box.Padding[sideTop] := Box.Padding[sideTop] + Max(0, Legend.MarginBoxHeight - Box.Border[sideTop]);
end;

function HasAutoMargin(Legend: TLayoutBox; Id: TCssPropertyId): Boolean;
var
  Value: PCssComputedValue;
begin
  Value := Legend.Style.Value(Id);
  Result := (Value^.Kind = cvKeyword) and (TCssKeyword(Value^.Keyword) = kwAuto);
end;

type
  TLegendSide = (lsStart, lsCentre, lsRight);

{ Where the legend goes along the top: its align attribute (left,
  centre, right), else its auto inline margins, else the fieldset's
  start side (the right in rtl). }
function LegendSide(Box, Legend: TLayoutBox): TLegendSide;
var
  Align: string;
begin
  Align := LowerCase(TElement(Legend.Node).GetAttribute('align'));
  if Align = 'center' then
    Exit(lsCentre);
  if Align = 'right' then
    Exit(lsRight);
  if Align = 'left' then
    Exit(lsStart);
  if HasAutoMargin(Legend, cpMarginLeft) and HasAutoMargin(Legend, cpMarginRight) then
    Exit(lsCentre);
  if HasAutoMargin(Legend, cpMarginLeft) then
    Exit(lsRight);
  if Box.Style.Keyword(cpDirection) = kwRtl then
    Exit(lsRight);
  Result := lsStart;
end;

procedure PlaceLegend(Box, Legend: TLayoutBox);
var
  Room: Single;
begin
  Room := Max(0, Box.ContentWidth - Legend.MarginBoxWidth);
  case LegendSide(Box, Legend) of
    lsCentre: Legend.Margin[sideLeft] := Legend.Margin[sideLeft] + Room / 2;
    lsRight: Legend.Margin[sideLeft] := Legend.Margin[sideLeft] + Room;
  end;
  Legend.X := Box.ContentLeft + Legend.Margin[sideLeft];
  Legend.Y := Max(0, (Box.Border[sideTop] - Legend.MarginBoxHeight) / 2) + Legend.Margin[sideTop];
end;

end.
