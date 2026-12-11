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
  Replaced elements: their intrinsic sizes and used sizes (CSS 2.2
  10.3.2, 10.4, 10.6.2).

  An image gives its pixel size (one image pixel per CSS pixel) and
  ratio; video, canvas, iframe, embed and object without one are 300 by
  150; an img without its image is 0 by 0 (the attributes' width and
  height arrive as presentational hints). The engine-drawn controls
  have the sizes of their fonts, as Firefox gives them: a text field of
  size characters and a textarea of cols by rows (a character the
  font's average width or its zero's, whichever is wider, rounded up to
  a pixel, and for proportional fonts a slop of the widest advance, at
  most two characters, less 4 px), 14 pixel check boxes and radio
  buttons, meters 5em by 1em, progress bars 10em by 1em and ranges 12em
  by 1.3em. Used sizes keep the ratio when only one side is given and
  when min/max sizes clamp an auto size.
}
unit Web.Layout.Replaced;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context;

procedure UpdateIntrinsicSize(Box: TReplacedBox);
{ The used border box width for a containing width (-1: unknown). }
function ReplacedContentWidth(Box: TReplacedBox; ContainingWidth: Single): Single;
{ Sets the box's edges, width and height. }
procedure LayoutReplaced(Box: TReplacedBox; const Input: TLayoutInput);

implementation

uses
  SysUtils, Math, Image.Scalable, Web.Atoms, Web.Dom, Css.PropertyIds, Css.ComputedValues, Css.Keywords, Web.Layout.Values, Web.Layout.TreeBuilder,
  Web.Text.FontInstances, Web.Layout.FormControls, Web.Media.Controls;

function AttributeNumber(Box: TLayoutBox; const Name: string; Default: Integer): Integer;
var
  Text: string;
  Code: Integer;
begin
  Result := Default;
  if (Box.Node = nil) or not Box.Node.IsElement then
    Exit;
  Text := Trim(TElement(Box.Node).GetAttribute(Name));
  if Text = '' then
    Exit;
  Val(Text, Result, Code);
  if (Code <> 0) or (Result <= 0) then
    Result := Default;
end;

function IsFrameElement(Box: TReplacedBox): Boolean;
begin
  Result := (Box.Node <> nil) and Box.Node.IsElement and (TElement(Box.Node).IsHtmlElement(AtomIframe) or
    TElement(Box.Node).IsHtmlElement(AtomFrame) or TElement(Box.Node).IsHtmlElement(AtomEmbed) or
    TElement(Box.Node).IsHtmlElement(AtomObject));
end;

{ The width of Columns characters of a text field or textarea in Font. }
function CharacterColumnsWidth(Font: TTextFont; Columns: Integer): Single;
var
  CharacterWidth, Slop: Double;
begin
  { The zero's advance, as Firefox measures a column (the OS/2 average
    width, wider in proportional fonts, only without a zero). }
  CharacterWidth := Font.AdvanceOf(Ord('0'));
  if CharacterWidth <= 0 then
    CharacterWidth := Font.AverageCharWidth;
  CharacterWidth := Ceil(CharacterWidth - 0.05);
  if CharacterWidth < 1 then
    CharacterWidth := 1;
  Result := Columns * CharacterWidth;
  { Room for wide characters in a proportional font (small sizes stay
    usable). }
  if Font.MaximumAdvance - CharacterWidth > 1 then
  begin
    Slop := Round(Max(0, Min(Font.MaximumAdvance, 2 * CharacterWidth) - 4));
    Result := Result + Slop;
  end;
end;

function IsProgressElement(Box: TReplacedBox): Boolean;
begin
  Result := (Box.Node <> nil) and Box.Node.IsElement and TElement(Box.Node).IsHtml and
    (TElement(Box.Node).LocalName = 'progress');
end;

procedure UpdateIntrinsicSize(Box: TReplacedBox);
var
  Scalable: TScalableImage;
  Font: TTextFont;
  LineHeight, Em, FieldWidth: Single;
begin
  Box.HasIntrinsicWidth := False;
  Box.HasIntrinsicHeight := False;
  Box.IntrinsicRatio := 0;
  Font := TextFontOf(Box.Style);
  Em := Box.Style.Value(cpFontSize)^.Number;
  LineHeight := Font.Ascent + Font.Descent;
  case Box.ControlKind of
    ControlImage:
      if Box.Image <> nil then
      begin
        if (Box.NaturalWidth > 0) and (Box.NaturalHeight > 0) then
        begin
          Box.IntrinsicWidth := Box.NaturalWidth;
          Box.IntrinsicHeight := Box.NaturalHeight;
        end
        else if Box.Image is TScalableImage then
        begin
          { An SVG without a width or height (or with a percentage) has
            no natural size on that side, only perhaps a ratio (its
            viewBox): an inline svg of a viewBox alone fills the width
            it is given, as in Gecko's outer SVG frame. }
          Scalable := TScalableImage(Box.Image);
          Box.HasIntrinsicWidth := Scalable.HasNaturalWidth;
          Box.HasIntrinsicHeight := Scalable.HasNaturalHeight;
          Box.IntrinsicWidth := Scalable.NaturalWidth;
          Box.IntrinsicHeight := Scalable.NaturalHeight;
          Box.IntrinsicRatio := Scalable.NaturalRatio;
          Exit;
        end
        else
        begin
          Box.IntrinsicWidth := Box.Image.Width;
          Box.IntrinsicHeight := Box.Image.Height;
        end;
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
      end
      else if (Box.Node <> nil) and TElement(Box.Node).IsHtmlElement(AtomImg) then
      begin
        Box.IntrinsicWidth := 0;
        Box.IntrinsicHeight := 0;
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
      end
      else if (Box.Node <> nil) and TElement(Box.Node).IsHtmlElement(Atomize('audio')) then
      begin
        { An audio element's controls: Firefox's 300 by 40, no ratio. }
        Box.IntrinsicWidth := AudioControlsWidth;
        Box.IntrinsicHeight := AudioControlsHeight;
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
        Exit;
      end
      else
      begin
        Box.IntrinsicWidth := 300;
        Box.IntrinsicHeight := 150;
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
        { A frame's 300 by 150 has no ratio (a width alone leaves the
          height at 150). }
        if IsFrameElement(Box) then
          Exit;
      end;
    ControlTextField:
      begin
        if not DateInputWidth(Box, FieldWidth) then
          FieldWidth := CharacterColumnsWidth(Font, AttributeNumber(Box, 'size', 20));
        Box.IntrinsicWidth := FieldWidth;
        { A line of text: the line-height when one is given (as other
          browsers do), else the font's height. }
        if Box.Style.Value(cpLineHeight)^.Kind = cvKeyword then
          Box.IntrinsicHeight := LineHeight
        else
          Box.IntrinsicHeight := UsedLineHeight(Box.Style);
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
      end;
    ControlTextArea:
      begin
        Box.IntrinsicWidth := CharacterColumnsWidth(Font, AttributeNumber(Box, 'cols', 20));
        Box.IntrinsicHeight := AttributeNumber(Box, 'rows', 2) * UsedLineHeight(Box.Style);
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
      end;
    ControlCheckbox, ControlRadio:
      begin
        Box.IntrinsicWidth := 14;
        Box.IntrinsicHeight := 14;
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
      end;
    ControlMeter:
      begin
        Box.IntrinsicWidth := 5 * Em;
        if IsProgressElement(Box) then
          Box.IntrinsicWidth := 10 * Em;
        Box.IntrinsicHeight := Em;
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
      end;
    ControlRange:
      begin
        Box.IntrinsicWidth := 12 * Em;
        Box.IntrinsicHeight := Round(1.3 * Em);
        Box.HasIntrinsicWidth := True;
        Box.HasIntrinsicHeight := True;
      end;
  end;
  { Only images (and the like) scale with a ratio: a form control's
    width and height are independent (a text field 100% wide keeps one
    line's height). }
  if (Box.ControlKind = ControlImage) and Box.HasIntrinsicWidth and Box.HasIntrinsicHeight and
    (Box.IntrinsicHeight > 0) then
    Box.IntrinsicRatio := Box.IntrinsicWidth / Box.IntrinsicHeight;
end;

{ Content box sizes. }
procedure UsedContentSize(Box: TReplacedBox; ContainingWidth, ContainingHeight: Single; out UsedWidth,
  UsedHeight: Single);
var
  HasWidth, HasHeight: Boolean;
  Value, MinValue, MaxValue: Single;
  HorizontalExtra, VerticalExtra: Single;
  IsBorderBox: Boolean;
begin
  UpdateIntrinsicSize(Box);
  IsBorderBox := Box.Style.Keyword(cpBoxSizing) = kwBorderBox;
  HorizontalExtra := 0;
  VerticalExtra := 0;
  if IsBorderBox then
  begin
    HorizontalExtra := HorizontalBorderPadding(Box);
    VerticalExtra := VerticalBorderPadding(Box);
  end;
  HasWidth := TryLength(Box.Style, cpWidth, ContainingWidth, UsedWidth);
  if HasWidth then
    UsedWidth := UsedWidth - HorizontalExtra;
  HasHeight := TryLength(Box.Style, cpHeight, ContainingHeight, UsedHeight);
  if HasHeight then
    UsedHeight := UsedHeight - VerticalExtra;
  if not HasWidth and not HasHeight then
  begin
    { CSS 2.2 10.3.2 and 10.6.2; with a ratio but neither natural side
      the width is what the containing block leaves (none when it is
      not known: the box adds nothing to its container's content
      sizes), as Gecko and Blink do. }
    if Box.HasIntrinsicWidth then
      UsedWidth := Box.IntrinsicWidth
    else if Box.HasIntrinsicHeight and (Box.IntrinsicRatio > 0) then
      UsedWidth := Box.IntrinsicHeight * Box.IntrinsicRatio
    else if Box.IntrinsicRatio > 0 then
    begin
      if ContainingWidth >= 0 then
        UsedWidth := Max(0, ContainingWidth - HorizontalBorderPadding(Box) - Box.Margin[sideLeft] -
          Box.Margin[sideRight])
      else
        UsedWidth := 0;
    end
    else
      UsedWidth := 300;
    if (Box.IntrinsicRatio > 0) and (Box.HasIntrinsicWidth or not Box.HasIntrinsicHeight) then
      UsedHeight := UsedWidth / Box.IntrinsicRatio
    else if Box.HasIntrinsicHeight then
      UsedHeight := Box.IntrinsicHeight
    else
      UsedHeight := 150;
  end
  else if not HasWidth then
  begin
    if Box.IntrinsicRatio > 0 then
      UsedWidth := UsedHeight * Box.IntrinsicRatio
    else if Box.HasIntrinsicWidth then
      UsedWidth := Box.IntrinsicWidth
    else
      UsedWidth := 300;
  end
  else if not HasHeight then
  begin
    if Box.IntrinsicRatio > 0 then
      UsedHeight := UsedWidth / Box.IntrinsicRatio
    else if Box.HasIntrinsicHeight then
      UsedHeight := Box.IntrinsicHeight
    else
      UsedHeight := 150;
  end;
  { max/min, keeping the ratio when the size came from it. }
  if TryLength(Box.Style, cpMaxWidth, ContainingWidth, MaxValue) and (UsedWidth > MaxValue - HorizontalExtra) then
  begin
    Value := MaxValue - HorizontalExtra;
    if not HasHeight and (Box.IntrinsicRatio > 0) then
      UsedHeight := Value / Box.IntrinsicRatio;
    UsedWidth := Value;
  end;
  if TryLength(Box.Style, cpMaxHeight, ContainingHeight, MaxValue) and (UsedHeight > MaxValue - VerticalExtra) then
  begin
    Value := MaxValue - VerticalExtra;
    if not HasWidth and (Box.IntrinsicRatio > 0) then
      UsedWidth := Value * Box.IntrinsicRatio;
    UsedHeight := Value;
  end;
  if TryLength(Box.Style, cpMinWidth, ContainingWidth, MinValue) and (UsedWidth < MinValue - HorizontalExtra) then
  begin
    Value := MinValue - HorizontalExtra;
    if not HasHeight and (Box.IntrinsicRatio > 0) then
      UsedHeight := Value / Box.IntrinsicRatio;
    UsedWidth := Value;
  end;
  if TryLength(Box.Style, cpMinHeight, ContainingHeight, MinValue) and (UsedHeight < MinValue - VerticalExtra) then
  begin
    Value := MinValue - VerticalExtra;
    if not HasWidth and (Box.IntrinsicRatio > 0) then
      UsedWidth := Value * Box.IntrinsicRatio;
    UsedHeight := Value;
  end;
  if UsedWidth < 0 then
    UsedWidth := 0;
  if UsedHeight < 0 then
    UsedHeight := 0;
end;

function ReplacedContentWidth(Box: TReplacedBox; ContainingWidth: Single): Single;
var
  UsedWidth, UsedHeight: Single;
begin
  ResolveBoxEdges(Box, ContainingWidth);
  UsedContentSize(Box, ContainingWidth, Indefinite, UsedWidth, UsedHeight);
  Result := UsedWidth + HorizontalBorderPadding(Box);
end;

procedure LayoutReplaced(Box: TReplacedBox; const Input: TLayoutInput);
var
  UsedWidth, UsedHeight: Single;
begin
  ResolveBoxEdges(Box, Input.AvailableWidth);
  UsedContentSize(Box, Input.AvailableWidth, Input.ContainingHeight, UsedWidth, UsedHeight);
  Box.Width := UsedWidth + HorizontalBorderPadding(Box);
  Box.Height := UsedHeight + VerticalBorderPadding(Box);
  if Input.WidthMode = wmFixed then
    Box.Width := Input.FixedWidth;
  if Input.FixedHeight >= 0 then
    Box.Height := Input.FixedHeight;
end;

end.
