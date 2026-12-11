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
  Form controls laid out as ordinary boxes with engine-made content.

  A drop-down select (no multiple, a size of one or none) shows its
  selected option, but is as wide as its widest option, plus room for
  the drop-down arrow at its end unless the page draws its own
  (appearance: none), as other browsers size it (Firefox's arrow button
  is 18 px wide).
}
unit Web.Layout.FormControls;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom, Web.Layout.Boxes;

const
  SelectArrowWidth = 18;

{ Whether Box is a drop-down select's own box. }
function IsDropDownSelect(Box: TLayoutBox): Boolean;
{ Whether a drop-down select draws its arrow. }
function DrawsSelectArrow(Box: TLayoutBox): Boolean;
{ The content width a drop-down select asks for: its widest option's
  text and the arrow. }
function DropDownSelectWidth(Box: TLayoutBox): Single;
{ Whether Box is a list box select's own box (multiple, or a size above
  1): its options are block children, shown size rows at a time. }
function IsListBoxSelect(Box: TLayoutBox): Boolean;
{ Whether Box is a replaced form control with a baseline of its own:
  a text field, a textarea, a checkbox or a radio button (drawn by the
  theme). }
function HasControlBaseline(Box: TLayoutBox): Boolean;
{ That baseline, from the top of its margin box: a text field's line of
  text (centred in its content box), a textarea's content box bottom,
  2px above a checkbox's or radio button's bottom edge (as Firefox). }
function ControlBaseline(Box: TLayoutBox): Single;
{ The content width of a date, time or datetime-local input (its
  fields' text and its button, as Firefox draws them); False for other
  inputs. }
function DateInputWidth(Box: TLayoutBox; out Width: Single): Boolean;
{ Whether Box is a file input's own box. }
function IsFileInputBox(Box: TLayoutBox): Boolean;
{ The text of a file input's button and of its label (Firefox's: the
  chosen file's name, how many there are, or that none is). }
function FileSelectorButtonText: string;
function FileInputLabel(Element: TElement): string;
{ How much narrower than 12em a file input's label is (its label takes
  at least that, as in Firefox). }
function FileLabelShortfall(Box: TLayoutBox): Single;
{ A list box's content height: its rows (size, 4 when multiple has no
  size) of the first option's height; ContentHeight is all of them. }
function ListBoxContentHeight(Box: TLayoutBox; ContentHeight: Single): Single;

implementation

uses
  SysUtils, Math, Web.Atoms, Web.Dom.FormControls, Css.PropertyIds, Css.Keywords, Web.Text.FontInstances,
  Web.Layout.Values, Web.Layout.TreeBuilder;

function IsSelectElementBox(Box: TLayoutBox): Boolean;
begin
  Result := (Box.Node <> nil) and Box.Node.IsElement and not (bfAnonymous in Box.Flags) and (Box.Kind <> bkText) and
    TElement(Box.Node).IsHtmlElement(AtomSelect);
end;

function HasControlBaseline(Box: TLayoutBox): Boolean;
begin
  Result := False;
  if not (Box is TReplacedBox) then
    Exit;
  case TReplacedBox(Box).ControlKind of
    ControlTextField, ControlTextArea: Result := True;
    ControlCheckbox, ControlRadio: Result := Box.Style.Keyword(cpAppearance) <> kwNone;
  end;
end;

function ControlBaseline(Box: TLayoutBox): Single;
const
  CheckboxBorderWidth = 2;
var
  Font: TTextFont;
begin
  case TReplacedBox(Box).ControlKind of
    ControlTextField:
      begin
        Font := TextFontOf(Box.Style);
        Result := Box.Margin[sideTop] + Box.ContentTop + (Box.ContentHeight - (Font.Ascent + Font.Descent)) / 2 +
          Font.Ascent;
      end;
    ControlTextArea:
      Result := Box.Margin[sideTop] + Box.ContentTop + Box.ContentHeight;
  else
    Result := Box.Margin[sideTop] + Max(0, Box.Height - CheckboxBorderWidth);
  end;
end;

function DateInputWidth(Box: TLayoutBox; out Width: Single): Boolean;
const
  { Firefox's calendar button and the room around the fields. }
  DateButtonWidth = 23;
  TimeFieldsSlack = 31;
  DateTimeSlack = 35;
  DateFields = 'mm / dd / yyyy';
  DateDigits = '00 / 00 / 0000';
  TimeFields = '-- : -- --';
  TimeDigits = '00 : 00 PM';
var
  Element: TElement;
  Font: TTextFont;
  InputType, DateText, TimeText: string;
  HasValue: Boolean;

  function Measure(const Text: string): Single;
  begin
    Result := Font.MeasureText(Text, 1, Length(Text));
  end;

begin
  Width := 0;
  Result := False;
  if (Box.Node = nil) or not Box.Node.IsElement then
    Exit;
  Element := TElement(Box.Node);
  if not Element.IsHtmlElement(AtomInput) then
    Exit;
  InputType := LowerCase(Element.GetAttribute('type'));
  if (InputType <> 'date') and (InputType <> 'time') and (InputType <> 'datetime-local') then
    Exit;
  Font := TextFontOf(Box.Style);
  HasValue := InputValue(Element) <> '';
  if HasValue then
  begin
    DateText := DateDigits;
    TimeText := TimeDigits;
  end
  else
  begin
    DateText := DateFields;
    TimeText := TimeFields;
  end;
  if InputType = 'date' then
    Width := Measure(DateText) + DateButtonWidth
  else if InputType = 'time' then
    Width := Measure(TimeText) + TimeFieldsSlack
  else
    Width := Measure(DateText + ', ' + TimeText) + DateTimeSlack;
  Result := True;
end;

function IsFileInputBox(Box: TLayoutBox): Boolean;
begin
  Result := (Box.Node <> nil) and Box.Node.IsElement and not (bfAnonymous in Box.Flags) and (Box.Kind <> bkText) and
    IsFileInput(TElement(Box.Node));
end;

function FileSelectorButtonText: string;
begin
  Result := 'Browse'#$E2#$80#$A6;
end;

function FileInputLabel(Element: TElement): string;
var
  Files: TSelectedFiles;
begin
  Files := InputFiles(Element);
  if Length(Files) = 1 then
    Result := Files[0].Name
  else if Length(Files) > 1 then
    Result := IntToStr(Length(Files)) + ' files selected.'
  else if Element.HasAttribute('multiple') then
    Result := 'No files selected.'
  else
    Result := 'No file selected.';
end;

function FileLabelShortfall(Box: TLayoutBox): Single;
var
  Text: string;
begin
  Text := FileInputLabel(TElement(Box.Node));
  Result := Max(0, 12 * Box.Style.FontSize - TextFontOf(Box.Style).MeasureText(Text, 1, Length(Text)));
end;

function IsListBoxSelect(Box: TLayoutBox): Boolean;
begin
  Result := IsSelectElementBox(Box) and not IsDropDownSelect(Box);
end;

function ListBoxRows(Element: TElement): Integer;
begin
  Result := StrToIntDef(Trim(Element.GetAttribute('size')), 0);
  if Result <= 1 then
    Result := 4;
end;

{ The first option's border box height (an option inside an optgroup
  too), or a line and the options' padding when there is none. }
function ListBoxRowHeight(Box: TLayoutBox): Single;
var
  Child: TLayoutBox;
begin
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if (Child.Node <> nil) and Child.Node.IsElement and TElement(Child.Node).IsHtmlElement(AtomOption) then
      Exit(Child.Height);
    if (Child.Node <> nil) and Child.Node.IsElement and TElement(Child.Node).IsHtmlElement(AtomOptgroup) and
      (Child.FirstChild <> nil) and (Child.FirstChild.NextSibling <> nil) then
      Exit(Child.FirstChild.NextSibling.Height);
    Child := Child.NextSibling;
  end;
  Result := Round(UsedLineHeight(Box.Style)) + 4;
end;

function ListBoxContentHeight(Box: TLayoutBox; ContentHeight: Single): Single;
begin
  Result := ListBoxRows(TElement(Box.Node)) * ListBoxRowHeight(Box);
end;

function IsDropDownSelect(Box: TLayoutBox): Boolean;
var
  Element: TElement;
begin
  Result := False;
  if (Box.Node = nil) or not Box.Node.IsElement or (bfAnonymous in Box.Flags) or (Box.Kind = bkText) then
    Exit;
  Element := TElement(Box.Node);
  if not Element.IsHtmlElement(AtomSelect) or Element.HasAttribute('multiple') then
    Exit;
  Result := StrToIntDef(Trim(Element.GetAttribute('size')), 1) <= 1;
end;

function DrawsSelectArrow(Box: TLayoutBox): Boolean;
begin
  Result := IsDropDownSelect(Box) and (Box.Style.Keyword(cpAppearance) <> kwNone);
end;

function DropDownSelectWidth(Box: TLayoutBox): Single;
var
  Options: TNodeArray;
  Font: TTextFont;
  Index: Integer;
  Text: string;
begin
  Result := 0;
  Font := TextFontOf(Box.Style);
  Options := SelectOptions(TElement(Box.Node));
  for Index := 0 to High(Options) do
  begin
    Text := Trim(DescendantTextContent(Options[Index]));
    if Options[Index].IsElement and TElement(Options[Index]).HasAttribute('label') then
      Text := TElement(Options[Index]).GetAttribute('label');
    if Text <> '' then
      Result := Max(Result, Font.MeasureText(Text, 1, Length(Text)));
  end;
  Result := Ceil(Result - 0.01);
  if DrawsSelectArrow(Box) then
    Result := Result + SelectArrowWidth;
end;

end.
