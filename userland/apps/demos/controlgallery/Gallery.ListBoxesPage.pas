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
}

{
  The List boxes page: a list box of twenty items, combo boxes (a
  drop-down list, one that can be typed in, a disabled one), a checked
  list box (a header, a disabled item, an item that may be mixed),
  a list box where several items are chosen at once (Ctrl and Shift),
  one in columns, one whose items the program draws (colours) and a
  disabled one. The options enable or disable them, let the first list
  choose several and sort it.

  It prints, besides the watched lists' changes:

    list TEXT             the first list box's choice
    combo TEXT            the drop-down list's choice
    checked TEXT 0|1      a checked list box item was toggled
    place NAME X Y        list-item-3 (the list's third item), combo (the
                          combo box), combo-second (its second item when
                          dropped), checked-item-2 (the checked list's
                          second item)
}
unit Gallery.ListBoxesPage;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Drawing.Rectangles,
  Controls.Base,
  Controls.Panels,
  Controls.ListBox,
  Controls.CheckedListBox,
  Controls.ComboBox,
  Gallery.PageBase;

type
  TListBoxesPage = class(TGalleryPage)
  private
    FList: TListBox;
    FCombo: TComboBox;
    FChecklist: TCheckedListBox;
    procedure BuildFirstRow;
    procedure BuildSecondRow;
    procedure BuildOptions;
    function AddList(const Caption: string; Left, Top, Width, Height: LongInt): TListBox;
    procedure ListChanged(Sender: TControl);
    procedure ComboChanged(Sender: TControl);
    procedure ItemChecked(Sender: TControl; Index: LongInt; Checked: Boolean);
    procedure DrawColorItem(Sender: TListBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
      State: TListItemDrawStates);
    procedure MultiSelectChanged(Sender: TControl);
    procedure SortedChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Windowing.Connection,
  Controls.Text,
  Controls.Toggles,
  Controls.OutlinedParts,
  Controls.ImageEffects;

const
  ColorNames: array[0..7] of string = ('Red', 'Orange', 'Gold', 'Green', 'Teal', 'Blue', 'Purple', 'Grey');
  ColorValues: array[0..7] of TColor = ($FFD03C30, $FFF08A24, $FFE8C020, $FF3A9A48, $FF20A0A0, $FF3060C0,
    $FF8048B0, $FF808080);

procedure TListBoxesPage.Build;
begin
  BuildFirstRow;
  BuildSecondRow;
  BuildOptions;
end;

function TListBoxesPage.AddList(const Caption: string; Left, Top, Width, Height: LongInt): TListBox;
begin
  AddCaption(Self, Caption, Left, Top, Width);
  Result := TListBox.Create(Self);
  Result.SetBounds(Left, Top + 18, Width, Height);
end;

procedure TListBoxesPage.BuildFirstRow;
var
  Index: LongInt;
  Combo: TComboBox;
begin
  FList := AddList('Ite&ms:', PageMargin, PageMargin, 130, 120);
  for Index := 1 to 20 do
    FList.Items.Add('Item ' + IntToStr(Index));
  FList.OnChange := @ListChanged;
  FList.Hint := 'A list box: one item chosen';
  WatchFocus(FList, 'item list');
  AddToEnabled(FList);
  AddCaption(Self, '&Combo boxes:', 146, PageMargin, 150);
  FCombo := TComboBox.Create(Self);
  FCombo.SetBounds(146, PageMargin + 18, 150, 22);
  FCombo.Items.Add('First');
  FCombo.Items.Add('Second');
  FCombo.Items.Add('Third');
  FCombo.ItemIndex := 0;
  FCombo.OnChange := @ComboChanged;
  FCombo.Hint := 'A drop-down list';
  WatchFocus(FCombo, 'drop-down list');
  AddToEnabled(FCombo);
  Combo := TComboBox.Create(Self);
  Combo.SetBounds(146, PageMargin + 46, 150, 22);
  Combo.Editable := True;
  for Index := 0 to High(ColorNames) do
    Combo.Items.Add(ColorNames[Index]);
  Combo.Text := 'Typed or chosen';
  Combo.Hint := 'A combo box that can be typed in';
  AddSubject(Combo, 'editable combo box');
  Combo := TComboBox.Create(Self);
  Combo.SetBounds(146, PageMargin + 74, 150, 22);
  Combo.Items.Add('Disabled');
  Combo.ItemIndex := 0;
  Combo.Enabled := False;
  AddCaption(Self, 'To &buy:', 304, PageMargin, 130);
  FChecklist := TCheckedListBox.Create(Self);
  FChecklist.SetBounds(304, PageMargin + 18, 130, 120);
  FChecklist.Items.Add('Apples');
  FChecklist.Items.Add('Pears');
  FChecklist.Items.Add('Plums');
  FChecklist.Items.Add('Cherries');
  FChecklist.Items.Add('Grapes');
  FChecklist.Items.Add('Later');
  FChecklist.Items.Add('Melons');
  FChecklist.Items.Add('Sold out');
  FChecklist.Checked[0] := True;
  FChecklist.AllowMixed := True;
  FChecklist.Header[5] := True;
  FChecklist.ItemEnabled[7] := False;
  FChecklist.OnItemCheck := @ItemChecked;
  FChecklist.Hint := 'A checked list box: Space or a click on a box ticks it';
  WatchFocus(FChecklist, 'checked list');
  AddToEnabled(FChecklist);
end;

procedure TListBoxesPage.BuildSecondRow;
var
  List: TListBox;
  Index: LongInt;
begin
  List := AddList('Several at once:', PageMargin, 156, 130, 100);
  List.MultiSelect := True;
  List.ExtendedSelect := True;
  for Index := 1 to 12 do
    List.Items.Add('Choice ' + IntToStr(Index));
  List.Hint := 'Ctrl+click and Shift+click choose several';
  AddSubject(List, 'multi-select list');
  List := AddList('In columns:', 146, 156, 150, 100);
  List.Columns := 2;
  for Index := 1 to 16 do
    List.Items.Add('Entry ' + IntToStr(Index));
  List.Hint := 'Items running down two columns, scrolled sideways';
  AddSubject(List, 'column list');
  List := AddList('Drawn here:', 304, 156, 130, 100);
  for Index := 0 to High(ColorNames) do
    List.Items.Add(ColorNames[Index]);
  List.OnDrawItem := @DrawColorItem;
  List.Hint := 'Items the program draws itself';
  AddSubject(List, 'drawn list');
  List := AddList('Disabled:', 442, 156, 90, 100);
  List.Items.Add('Cannot');
  List.Items.Add('be chosen');
  List.ItemIndex := 0;
  List.Enabled := False;
end;

procedure TListBoxesPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 442, PageMargin, 90, 138);
  AddEnabledOption(Group, 8, 22);
  AddOption(Group, 'Se&veral', 8, 46, False, @MultiSelectChanged).Hint :=
    'The first list chooses several items';
  AddOption(Group, 'S&orted', 8, 70, False, @SortedChanged).Hint := 'The first list sorted';
end;

procedure TListBoxesPage.ListChanged(Sender: TControl);
begin
  if FList.MultiSelect then
    Log('list ' + IntToStr(FList.SelectedCount) + ' selected')
  else if FList.ItemIndex >= 0 then
    Log('list ' + FList.Items[FList.ItemIndex]);
end;

procedure TListBoxesPage.ComboChanged(Sender: TControl);
begin
  Log('combo ' + FCombo.Text);
end;

procedure TListBoxesPage.ItemChecked(Sender: TControl; Index: LongInt; Checked: Boolean);
begin
  Log(Format('checked %s %d', [FChecklist.Items[Index], Ord(Checked)]));
end;

{ A swatch of the colour and its name, the selection and focus drawn as
  the list draws its own. }
procedure TListBoxesPage.DrawColorItem(Sender: TListBox; var Canvas: TCanvas; Index: LongInt;
  const Row: TRectangle; State: TListItemDrawStates);
var
  Swatch: TRectangle;
  TextBox: TRectangle;
  TextColor: TColor;
begin
  TextColor := Sender.FieldTextColor;
  if ItemDrawSelected in State then
  begin
    DrawItemSelection(Canvas, Row);
    TextColor := SelectedItemTextColor;
  end;
  if ItemDrawDisabled in State then
    TextColor := GreyedColor(TextColor);
  Swatch := MakeRectangle(Row.Left + Scaled(6), Row.Top + Scaled(3), Scaled(14), RectangleHeight(Row) - Scaled(6));
  FillRectangle(Canvas, Swatch, ColorValues[Index]);
  TextBox := Row;
  TextBox.Left := Swatch.Right + Scaled(6);
  DrawTextInBox(Canvas, Sender.ControlFace, Sender.Items[Index], TextBox, AlignTextLeft, TextColor);
  if ItemDrawFocused in State then
    DrawItemFocus(Canvas, Row, TextColor);
end;

procedure TListBoxesPage.MultiSelectChanged(Sender: TControl);
begin
  FList.MultiSelect := TCheckBox(Sender).Checked;
  FList.ExtendedSelect := FList.MultiSelect;
end;

procedure TListBoxesPage.SortedChanged(Sender: TControl);
begin
  FList.Items.Sorted := TCheckBox(Sender).Checked;
  FList.Invalidate;
end;

procedure TListBoxesPage.TellPlaces;
var
  RowHeight: LongInt;
begin
  RowHeight := FList.ItemHeight;
  TellPlace('list-item-3', FList, Scaled(30), 2 + 2 * RowHeight + RowHeight div 2);
  TellMiddle('combo', FCombo);
  TellPlace('combo-second', FCombo, Scaled(30), RectangleHeight(FCombo.PixelBounds) + 2 + RowHeight + RowHeight div 2);
  TellPlace('checked-item-2', FChecklist, Scaled(60), 2 + FChecklist.ItemHeight + FChecklist.ItemHeight div 2);
end;

end.
