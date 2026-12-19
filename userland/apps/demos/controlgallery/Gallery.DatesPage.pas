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
  The Dates and times page: date and time pickers - a date (starting on
  a fixed day, so its dropped calendar shows the same month whenever
  the gallery runs), a time with a check box (none until ticked) in a
  pattern of its own, a long date and a date with its time - and a
  month calendar with week numbers, two days in bold and up to a week
  chosen at once. The options enable or disable them, show week
  numbers and today, and let the calendar choose one day or a week.

  It prints, besides the watched controls' changes:

    date YYYY-MM-DD       the date picker's date
    time TEXT|none        the time picker's time (none: unchecked)
    long TEXT             the long date's or the date and time's value
    calendar FIRST LAST   the calendar's chosen days
    place NAME X Y        date-button (the date picker's drop button)
                          and calendar-day-20 (the 20th in its dropped
                          calendar, its own pop-up window, when it drops)
}
unit Gallery.DatesPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.Calendar,
  Controls.DateTimePicker,
  Gallery.PageBase;

type
  TDatesPage = class(TGalleryPage)
  private
    FDatePicker: TDateTimePicker;
    FTimePicker: TDateTimePicker;
    FCalendar: TCalendar;
    procedure BuildPickers;
    procedure BuildCalendar;
    procedure BuildOptions;
    procedure PickerChanged(Sender: TControl);
    procedure OtherPickerChanged(Sender: TControl);
    procedure CalendarChanged(Sender: TControl);
    procedure CalendarDropped(Sender: TControl);
    procedure WeekNumbersChanged(Sender: TControl);
    procedure TodayChanged(Sender: TControl);
    procedure WeekChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Windows,
  Windowing.Connection,
  Controls.Toggles,
  Controls.CalendarDates,
  Gallery.Output;

const
  PickerWidth = 210;

procedure TDatesPage.Build;
begin
  BuildPickers;
  BuildCalendar;
  BuildOptions;
end;

procedure TDatesPage.BuildPickers;
var
  Picker: TDateTimePicker;
begin
  AddCaption(Self, 'D&ate:', PageMargin, PageMargin, PickerWidth);
  FDatePicker := TDateTimePicker.Create(Self);
  FDatePicker.SetBounds(PageMargin, 26, 150, 22);
  FDatePicker.Date := MakeCalendarDate(2026, 11, 16);
  FDatePicker.OnChange := @PickerChanged;
  FDatePicker.OnDropDown := @CalendarDropped;
  FDatePicker.Hint := 'A date picker: type in its parts, or drop its calendar';
  WatchFocus(FDatePicker, 'date picker');
  AddCaption(Self, 'Ti&me (none until ticked):', PageMargin, 54, PickerWidth);
  FTimePicker := TDateTimePicker.Create(Self);
  FTimePicker.Kind := DateTimeKindTime;
  FTimePicker.Format := DateTimeFormatCustom;
  FTimePicker.CustomPattern := 'h:mm:ss tt';
  FTimePicker.ShowCheckBox := True;
  FTimePicker.SetBounds(PageMargin, 72, 150, 22);
  FTimePicker.OnChange := @PickerChanged;
  WatchFocus(FTimePicker, 'time picker');
  AddCaption(Self, '&Long date:', PageMargin, 100, PickerWidth);
  Picker := TDateTimePicker.Create(Self);
  Picker.Format := DateTimeFormatLong;
  Picker.Date := MakeCalendarDate(2026, 11, 16);
  Picker.SetBounds(PageMargin, 118, PickerWidth, 22);
  Picker.OnChange := @OtherPickerChanged;
  AddToEnabled(Picker);
  AddCaption(Self, 'Date and t&ime:', PageMargin, 146, PickerWidth);
  Picker := TDateTimePicker.Create(Self);
  Picker.Kind := DateTimeKindDateTime;
  Picker.SetBounds(PageMargin, 164, PickerWidth, 22);
  Picker.OnChange := @OtherPickerChanged;
  AddToEnabled(Picker);
  AddToEnabled(FDatePicker);
  AddToEnabled(FTimePicker);
end;

procedure TDatesPage.BuildCalendar;
var
  Width: LongInt;
  Height: LongInt;
  Today: TCalendarDate;
begin
  AddCaption(Self, '&Calendar:', 236, PageMargin, 200);
  FCalendar := TCalendar.Create(Self);
  FCalendar.ShowWeekNumbers := True;
  FCalendar.ShowToday := False;
  FCalendar.MaxSelectionCount := 7;
  Today := LocalToday;
  FCalendar.AddBoldDate(MakeCalendarDate(Today.Year, Today.Month, 1));
  FCalendar.AddBoldDate(MakeCalendarDate(Today.Year, Today.Month, 15));
  FCalendar.GetPreferredSize(Width, Height);
  FCalendar.SetBounds(236, 26, Width, Height);
  FCalendar.OnDateChanged := @CalendarChanged;
  FCalendar.Hint := 'A month calendar: Shift chooses up to a week; the 1st and 15th in bold';
  WatchFocus(FCalendar, 'calendar');
  AddToEnabled(FCalendar);
end;

procedure TDatesPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', PageMargin, 196, PickerWidth, 118);
  AddEnabledOption(Group, 10, 20);
  AddOption(Group, '&Week numbers', 10, 42, True, @WeekNumbersChanged);
  AddOption(Group, '&Today shown', 10, 64, False, @TodayChanged);
  AddOption(Group, 'A wee&k at once', 10, 86, True, @WeekChanged).Hint :=
    'The calendar chooses up to seven days, or one';
end;

procedure TDatesPage.PickerChanged(Sender: TControl);
begin
  if Sender = FDatePicker then
    Log('date ' + DateToIsoText(FDatePicker.Date))
  else if FTimePicker.Checked then
    Log('time ' + FTimePicker.ValueText)
  else
    Log('time none');
end;

procedure TDatesPage.OtherPickerChanged(Sender: TControl);
begin
  Log('long ' + TDateTimePicker(Sender).ValueText);
end;

procedure TDatesPage.CalendarChanged(Sender: TControl);
begin
  Log('calendar ' + DateToIsoText(FCalendar.SelectionStart) + ' ' + DateToIsoText(FCalendar.SelectionEnd));
end;

{ Where a day of the dropped calendar is (it is in its own pop-up
  window): the 20th, to click. }
procedure TDatesPage.CalendarDropped(Sender: TControl);
var
  Dropped: TCalendar;
  Cell: TRectangle;
begin
  Dropped := FDatePicker.DroppedCalendar;
  if (Dropped = nil) or not (Dropped.Host.OwnerWindow is TWindow) then
    Exit;
  Cell := Dropped.DateBounds(MakeCalendarDate(Dropped.ShownYear, Dropped.ShownMonth, 20));
  if RectangleIsEmpty(Cell) then
    Exit;
  Gallery.Output.TellPlace(TWindow(Dropped.Host.OwnerWindow), 'calendar-day-20', Dropped,
    (Cell.Left + Cell.Right) div 2, (Cell.Top + Cell.Bottom) div 2);
end;

procedure TDatesPage.WeekNumbersChanged(Sender: TControl);
var
  Width: LongInt;
  Height: LongInt;
begin
  FCalendar.ShowWeekNumbers := TCheckBox(Sender).Checked;
  FCalendar.GetPreferredSize(Width, Height);
  FCalendar.SetBounds(236, 26, Width, Height);
end;

procedure TDatesPage.TodayChanged(Sender: TControl);
begin
  FCalendar.ShowToday := TCheckBox(Sender).Checked;
end;

procedure TDatesPage.WeekChanged(Sender: TControl);
begin
  if TCheckBox(Sender).Checked then
    FCalendar.MaxSelectionCount := 7
  else
    FCalendar.MaxSelectionCount := 1;
end;

procedure TDatesPage.TellPlaces;
begin
  TellPlace('date-button', FDatePicker, RectangleWidth(FDatePicker.PixelBounds) - Scaled(9),
    RectangleHeight(FDatePicker.PixelBounds) div 2);
end;

end.
