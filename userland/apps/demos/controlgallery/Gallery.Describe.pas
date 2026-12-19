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
  What a control's state is, in a few words, for the event log: a check
  box's tick, an edit box's text, a slider's position, a list's choice.
  '' for a control with no state worth telling.
}
unit Gallery.Describe;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base;

function DescribeState(Control: TControl): string;

implementation

uses
  SysUtils,
  Controls.Text,
  Controls.CheckMarks,
  Controls.Buttons,
  Controls.Toggles,
  Controls.EditBox,
  Controls.PasswordBox,
  Controls.NumericUpDown,
  Controls.Slider,
  Controls.ScrollBar,
  Controls.ProgressBar,
  Controls.ComboBox,
  Controls.ListBox,
  Controls.CheckedListBox,
  Controls.TreeView,
  Controls.ListView,
  Controls.ItemView,
  Controls.TabControl,
  Controls.TabStrip,
  Controls.CalendarDates,
  Controls.Calendar,
  Controls.DateTimePicker,
  Controls.DisclosureButton,
  Controls.ToolBar,
  Controls.TextView,
  Controls.SplitContainer,
  Controls.ColorSpectrum;

const
  CheckStateNames: array[TCheckState] of string = ('unchecked', 'checked', 'mixed');
  OnOff: array[Boolean] of string = ('off', 'on');

function Quoted(const Text: string): string;
begin
  Result := '"' + Text + '"';
end;

function DescribeListBox(List: TListBox): string;
begin
  if List.MultiSelect then
    Result := IntToStr(List.SelectedCount) + ' selected'
  else if (List.ItemIndex >= 0) and (List.ItemIndex < List.Items.Count) then
    Result := List.Items[List.ItemIndex]
  else
    Result := 'nothing chosen';
end;

function DescribeListView(List: TListView): string;
begin
  if (List.ItemIndex >= 0) and (List.ItemIndex < List.RowCount) then
    Result := List.Cells[List.ItemIndex, 0] + ', ' + IntToStr(List.SelectedCount) + ' selected'
  else
    Result := IntToStr(List.SelectedCount) + ' selected';
end;

function DescribeItemView(View: TItemView): string;
begin
  if (View.ItemIndex >= 0) and (View.ItemIndex < View.Count) then
    Result := View[View.ItemIndex].Caption + ', ' + IntToStr(View.SelectedCount) + ' selected'
  else
    Result := IntToStr(View.SelectedCount) + ' selected';
end;

function DescribeDates(Calendar: TCalendar): string;
begin
  Result := DateToIsoText(Calendar.SelectionStart);
  if DateToIsoText(Calendar.SelectionEnd) <> Result then
    Result := Result + ' to ' + DateToIsoText(Calendar.SelectionEnd);
end;

function DescribeState(Control: TControl): string;
begin
  Result := '';
  if Control is TCheckBox then
    Result := CheckStateNames[TCheckBox(Control).State]
  else if Control is TRadioButton then
    Result := OnOff[TRadioButton(Control).Checked]
  else if Control is TButton then
  begin
    if TButton(Control).StaysDown then
      Result := OnOff[TButton(Control).Down];
  end
  else if Control is TToolButton then
  begin
    if TToolButton(Control).IsToggle then
      Result := OnOff[TToolButton(Control).Down];
  end
  else if Control is TDisclosureButton then
    Result := OnOff[TDisclosureButton(Control).Expanded]
  else if Control is TPasswordBox then
  begin
    if TPasswordBox(Control).IsEmpty then
      Result := 'empty'
    else
      Result := IntToStr(StrLen(TPasswordBox(Control).Password)) + ' bytes typed';
  end
  else if Control is TEditBox then
    Result := Quoted(Control.Text)
  else if Control is TNumericUpDown then
    Result := TNumericUpDown(Control).Editor.Text
  else if Control is TSlider then
    Result := IntToStr(TSlider(Control).Position)
  else if Control is TScrollBar then
    Result := IntToStr(TScrollBar(Control).Position)
  else if Control is TProgressBar then
    Result := IntToStr(TProgressBar(Control).Position)
  else if Control is TComboBox then
    Result := Quoted(Control.Text)
  else if Control is TListBox then
    Result := DescribeListBox(TListBox(Control))
  else if Control is TTreeView then
  begin
    if TTreeView(Control).Selected <> nil then
      Result := TTreeView(Control).Selected.Text;
  end
  else if Control is TListView then
    Result := DescribeListView(TListView(Control))
  else if Control is TItemView then
    Result := DescribeItemView(TItemView(Control))
  else if Control is TTabControl then
  begin
    if TTabControl(Control).PageIndex >= 0 then
      Result := TextWithoutMnemonic(TTabControl(Control).PageCaption[TTabControl(Control).PageIndex]);
  end
  else if Control is TTabStrip then
  begin
    if TTabStrip(Control).ActiveIndex >= 0 then
      Result := TTabStrip(Control).TabCaption[TTabStrip(Control).ActiveIndex];
  end
  else if Control is TDateTimePicker then
  begin
    if TDateTimePicker(Control).ShowCheckBox and not TDateTimePicker(Control).Checked then
      Result := 'none'
    else
      Result := TDateTimePicker(Control).ValueText;
  end
  else if Control is TCalendar then
    Result := DescribeDates(TCalendar(Control))
  else if Control is TTextView then
    Result := IntToStr(TTextView(Control).Lines.Count) + ' lines'
  else if Control is TSplitContainer then
    Result := 'split at ' + IntToStr(TSplitContainer(Control).SplitterDistance)
  else if Control is TColorSpectrum then
    Result := Format('hue %d, saturation %d', [TColorSpectrum(Control).Hue, TColorSpectrum(Control).Saturation])
  else if Control is TLuminanceBar then
    Result := 'luminance ' + IntToStr(TLuminanceBar(Control).Luminance);
end;

end.
