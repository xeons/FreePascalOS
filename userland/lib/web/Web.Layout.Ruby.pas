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
  Ruby layout (CSS Ruby 1).

  A ruby container is an atomic inline box (Web.Layout.TreeBuilder made
  its children blocks): its bases and annotations pair up by segment (a
  run of bases, then the run of annotations after it: the n-th
  annotation goes over the n-th base), and each pair is a column as wide
  as the wider of the two, both centred in it. The bases share a
  baseline, the container's. An annotation's line box sits on the
  base's em box (ruby-position over, the default) or hangs below it
  (under).

  The container is as tall as the bases' line boxes with the
  annotations added, the annotations taking from the bases' half-leading
  what it leaves room for (as Firefox does): a line holding ruby grows
  only by what the annotations need beyond the leading.
}
unit Web.Layout.Ruby;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context;

{ Lays out the ruby container Box (its width found as for an inline
  block). }
procedure LayoutRubyContainer(Box: TLayoutBox; const Input: TLayoutInput);
{ The ruby container's content widths (without its border and padding):
  its columns side by side, never broken. }
procedure RubyContentWidths(Box: TLayoutBox; out MinWidth, MaxWidth: Single);

implementation

uses
  Math, Css.Keywords, Css.PropertyIds, Web.Layout.Values, Web.Layout.Sizing, Web.Layout.Dispatch,
  Web.Text.FontInstances;

type
  TRubyColumn = record
    Base, Annotation: TLayoutBox;
    Width: Single;
  end;
  TRubyColumns = array of TRubyColumn;

{ The columns: each segment's bases paired in order with its
  annotations (a missing one left nil). }
function RubyColumns(Box: TLayoutBox): TRubyColumns;
var
  Bases, Annotations: array of TLayoutBox;
  Child: TLayoutBox;
  Count: Integer;

  procedure FlushSegment;
  var
    Index, Pairs: Integer;
  begin
    Pairs := Max(Length(Bases), Length(Annotations));
    for Index := 0 to Pairs - 1 do
    begin
      SetLength(Result, Count + 1);
      Result[Count].Base := nil;
      Result[Count].Annotation := nil;
      Result[Count].Width := 0;
      if Index < Length(Bases) then
        Result[Count].Base := Bases[Index];
      if Index < Length(Annotations) then
        Result[Count].Annotation := Annotations[Index];
      Inc(Count);
    end;
    Bases := nil;
    Annotations := nil;
  end;

begin
  Result := nil;
  Count := 0;
  Bases := nil;
  Annotations := nil;
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if bfRubyText in Child.Flags then
    begin
      SetLength(Annotations, Length(Annotations) + 1);
      Annotations[High(Annotations)] := Child;
    end
    else
    begin
      if Length(Annotations) > 0 then
        FlushSegment;
      SetLength(Bases, Length(Bases) + 1);
      Bases[High(Bases)] := Child;
    end;
    Child := Child.NextSibling;
  end;
  FlushSegment;
end;

procedure RubyContentWidths(Box: TLayoutBox; out MinWidth, MaxWidth: Single);
var
  Columns: TRubyColumns;
  Index: Integer;
  Width, BaseMin, BaseMax, TextMin, TextMax: Single;
begin
  Columns := RubyColumns(Box);
  Width := 0;
  for Index := 0 to High(Columns) do
  begin
    BaseMax := 0;
    TextMax := 0;
    if Columns[Index].Base <> nil then
      IntrinsicWidths(Columns[Index].Base, BaseMin, BaseMax);
    if Columns[Index].Annotation <> nil then
      IntrinsicWidths(Columns[Index].Annotation, TextMin, TextMax);
    Width := Width + Max(BaseMax, TextMax);
  end;
  MinWidth := Width;
  MaxWidth := Width;
end;

{ ruby-position is the annotation container's: an rtc's own, or for an
  rt straight in the ruby the (anonymous) container's, which takes the
  ruby's. }
function IsUnder(Annotation: TLayoutBox): Boolean;
var
  Container: TLayoutBox;
begin
  Container := Annotation;
  if (DisplayKeyword(Annotation.Style) <> kwRubyTextContainer) and (Annotation.Parent <> nil) then
    Container := Annotation.Parent;
  Result := Container.Style.Keyword(cpRubyPosition) = kwUnder;
end;

{ How far a box's text content area reaches beyond its line box at the
  top (negative when the line box is the taller). }
function ContentOverhang(Box: TLayoutBox): Single;
var
  Font: TTextFont;
begin
  Font := TextFontOf(Box.Style);
  Result := (Font.Ascent + Font.Descent - UsedLineHeight(Box.Style)) / 2;
end;

{ A base or annotation of one line becomes its text's content area (an
  inline box's, as CSS has them): the leading goes. False when it keeps
  its line boxes. }
function TrimToContentArea(Box: TLayoutBox): Boolean;
var
  Font: TTextFont;
  Above, Below: Single;
begin
  Result := False;
  if not (bfChildrenInline in Box.Flags) or (Box.Inline = nil) or (Box.Inline.LineCount <> 1) or
    (Box.FirstBaseline < 0) or not IsAutoValue(Box.Style, cpHeight) then
    Exit;
  Font := TextFontOf(Box.Style);
  Above := Box.FirstBaseline - Box.ContentTop - Font.Ascent;
  Below := Box.ContentHeight - (Box.FirstBaseline - Box.ContentTop) - Font.Descent;
  ShiftLayoutContents(Box, -Above);
  Box.Height := Box.Height - Above - Below;
  Box.ContentExtent := Box.ContentExtent - Above - Below;
  Result := True;
end;

procedure LayoutRubyContainer(Box: TLayoutBox; const Input: TLayoutInput);
var
  Columns: TRubyColumns;
  Column: ^TRubyColumn;
  Annotation: TLayoutBox;
  ChildInput: TLayoutInput;
  Index: Integer;
  Font: TTextFont;
  X, Leading, EmTop, EmBottom, Top, Bottom, Overhang, Shift: Single;
  Trimmed: Boolean;
begin
  ComputeUsedWidth(Box, Input);
  Box.FirstBaseline := -1;
  Box.LastBaseline := -1;
  Columns := RubyColumns(Box);
  ChildInput := MakeChildInput(Input, Max(Box.ContentWidth, 0), Indefinite, wmShrinkToFit);
  ChildInput.Floats := nil;
  ChildInput.BfcX := 0;
  ChildInput.BfcY := 0;
  { The container's own font gives the bases' metrics; positions are
    first taken from the baseline (0), then moved down. }
  Font := TextFontOf(Box.Style);
  Leading := Max(0, (UsedLineHeight(Box.Style) - (Font.Ascent + Font.Descent)) / 2);
  EmTop := -Font.Ascent + (Font.Ascent + Font.Descent - Box.Style.FontSize) / 2;
  EmBottom := EmTop + Box.Style.FontSize;
  Top := -Font.Ascent - Leading;
  Bottom := Font.Descent + Leading;
  X := 0;
  for Index := 0 to High(Columns) do
  begin
    Column := @Columns[Index];
    if Column^.Base <> nil then
    begin
      LayoutBox(Column^.Base, ChildInput);
      TrimToContentArea(Column^.Base);
      Column^.Width := Column^.Base.MarginBoxWidth;
    end;
    Trimmed := False;
    if Column^.Annotation <> nil then
    begin
      LayoutBox(Column^.Annotation, ChildInput);
      Trimmed := TrimToContentArea(Column^.Annotation);
      Column^.Width := Max(Column^.Width, Column^.Annotation.MarginBoxWidth);
    end;
    if Column^.Base <> nil then
    begin
      Column^.Base.X := X + (Column^.Width - Column^.Base.MarginBoxWidth) / 2 + Column^.Base.Margin[sideLeft];
      { Its baseline on the container's. }
      if Column^.Base.FirstBaseline >= 0 then
        Column^.Base.Y := -Column^.Base.FirstBaseline
      else
        Column^.Base.Y := -Font.Ascent;
    end;
    Annotation := Column^.Annotation;
    if Annotation <> nil then
    begin
      Annotation.X := X + (Column^.Width - Annotation.MarginBoxWidth) / 2 + Annotation.Margin[sideLeft];
      { Its line box against the bases' em box: a trimmed box is its
        content area, the overhang beyond that line box. }
      Overhang := ContentOverhang(Annotation);
      if IsUnder(Annotation) then
      begin
        if Trimmed then
          Annotation.Y := EmBottom - Overhang
        else
          Annotation.Y := EmBottom;
        Annotation.Y := Annotation.Y + Annotation.Margin[sideTop];
        if Trimmed then
          Bottom := Max(Bottom, Annotation.Y + Annotation.Height - Leading)
        else
          Bottom := Max(Bottom, Annotation.Y + Annotation.Height + Overhang - Leading);
      end
      else
      begin
        if Trimmed then
          Annotation.Y := EmTop + Overhang - Annotation.Height
        else
          Annotation.Y := EmTop - Annotation.Height;
        Annotation.Y := Annotation.Y - Annotation.Margin[sideBottom];
        if Trimmed then
          Top := Min(Top, Annotation.Y + Leading)
        else
          Top := Min(Top, Annotation.Y - Overhang + Leading);
      end;
    end;
    X := X + Column^.Width;
  end;
  { The container's own box is the bases' content area (as an inline
    box's); the annotations and leading beyond it are margins to the
    line, so they count in its height without moving what the container
    contains (an absolutely positioned box in it, its background). }
  Shift := Box.ContentTop + Font.Ascent;
  for Index := 0 to High(Columns) do
  begin
    Column := @Columns[Index];
    if Column^.Base <> nil then
    begin
      Column^.Base.X := Column^.Base.X + Box.ContentLeft;
      Column^.Base.Y := Column^.Base.Y + Shift;
    end;
    if Column^.Annotation <> nil then
    begin
      Column^.Annotation.X := Column^.Annotation.X + Box.ContentLeft;
      Column^.Annotation.Y := Column^.Annotation.Y + Shift;
    end;
  end;
  Box.ContentExtent := Font.Ascent + Font.Descent;
  ComputeUsedHeight(Box, Input, Font.Ascent + Font.Descent);
  Box.Margin[sideTop] := Box.Margin[sideTop] + (-Font.Ascent - Top);
  Box.Margin[sideBottom] := Box.Margin[sideBottom] + Max(0, Bottom - Font.Descent);
  Box.FirstBaseline := Box.ContentTop + Font.Ascent;
  Box.LastBaseline := Box.FirstBaseline;
end;

end.
