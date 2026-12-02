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
  The calendar a click on the taskbar clock opens: the time with its
  seconds and today's date, a month calendar
  (Controls.Calendar) on today, the user's extra clocks (each a zone of
  the system's time zones, Sys.TimeZones, with its label:
  Taskbar/ExtraClocks) and a button that opens the Control Panel's date
  and time page. The time is brought up to date every second while it
  is open. A pop-up like a menu, next to the taskbar.

  It says "calendar-flyout" when it opens and "calendar-clock LABEL
  HH:MM" for each extra clock.
}
unit Desktop.CalendarFlyout;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.Window,
  Controls.Popups,
  Controls.Labels,
  Controls.Buttons,
  Controls.Calendar;

type
  TCalendarFlyout = class(TPopupWindow)
  private
    FTime: TLabel;
    FDate: TLabel;
    FCalendar: TCalendar;
    FClockLabels: array of TLabel;
    FClockZones: TStringArray;
    FClockCaptions: TStringArray;
    FSettings: TButton;
    procedure Refresh;
    procedure SettingsClicked(Sender: TControl);
  protected
    procedure TimerFired(TimerId: LongWord); override;
    procedure KeyDown(Code, Character, Modifiers: LongWord); override;
  public
    { Next to the taskbar at the clock (X, Y on the screen, logical
      units), with the extra clocks ExtraClocks (zone, tab, label). }
    constructor CreateFlyout(AOwner: TControlWindow; X, Y: LongInt; const ExtraClocks: TStringArray);
    procedure Open;
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.Time,
  Sys.LocalTime,
  Sys.TimeZones,
  Windowing.Connection,
  Controls.Text,
  Controls.Panels,
  Controls.CalendarDates,
  Desktop.Clock,
  Desktop.Programs,
  Desktop.TaskbarOptions,
  Desktop.TaskbarPlace,
  Desktop.Report,
  Controls.Keys;

const
  { Logical units. }
  FlyoutWidth = 260;
  Margin = 10;
  CalendarHeight = 180;
  ClockRow = 20;
  RefreshTimer = 1;
  MonthNames: array[1..12] of string = ('January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
    'September', 'October', 'November', 'December');
  DayNames: array[0..6] of string = ('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday');

constructor TCalendarFlyout.CreateFlyout(AOwner: TControlWindow; X, Y: LongInt; const ExtraClocks: TStringArray);
var
  Height: LongInt;
  Left: LongInt;
  Top: LongInt;
  Frame: TPanel;
  Index: LongInt;
  Row: LongInt;
  Local: TLocalTime;
  Today: TCalendarDate;
begin
  SetLength(FClockZones, Length(ExtraClocks));
  SetLength(FClockCaptions, Length(ExtraClocks));
  for Index := 0 to High(ExtraClocks) do
    SplitClockLine(ExtraClocks[Index], FClockZones[Index], FClockCaptions[Index]);
  Height := Margin + 34 + 20 + 6 + CalendarHeight + Length(ExtraClocks) * ClockRow + 8 + 26 + Margin;
  PlaceNextToTaskbarAt(X, Y, FlyoutWidth, Height, Left, Top);
  inherited CreatePopup(AOwner, Left, Top, FlyoutWidth, Height);
  Frame := TPanel.Create(Root);
  Frame.Edge := PanelRaised;
  Frame.Align := AlignClient;
  FTime := TLabel.Create(Root);
  FTime.ShowsMnemonic := False;
  FTime.SetBounds(Margin, Margin, FlyoutWidth - 2 * Margin, 34);
  FDate := TLabel.Create(Root);
  FDate.ShowsMnemonic := False;
  FDate.SetBounds(Margin, Margin + 34, FlyoutWidth - 2 * Margin, 20);
  FCalendar := TCalendar.Create(Root);
  FCalendar.SetBounds(Margin, Margin + 60, FlyoutWidth - 2 * Margin, CalendarHeight);
  DecodeLocalTime(CurrentTime, Local);
  Today.Year := Local.DateTime.Year;
  Today.Month := Local.DateTime.Month;
  Today.Day := Local.DateTime.Day;
  FCalendar.Date := Today;
  Row := Margin + 60 + CalendarHeight + 4;
  SetLength(FClockLabels, Length(ExtraClocks));
  for Index := 0 to High(ExtraClocks) do
  begin
    FClockLabels[Index] := TLabel.Create(Root);
    FClockLabels[Index].ShowsMnemonic := False;
    FClockLabels[Index].SetBounds(Margin, Row + Index * ClockRow, FlyoutWidth - 2 * Margin, ClockRow);
  end;
  FSettings := TButton.Create(Root);
  FSettings.Text := 'Date and time &settings...';
  FSettings.SetBounds(Margin, Height - Margin - 26, FlyoutWidth - 2 * Margin, 26);
  FSettings.OnClick := @SettingsClicked;
  Refresh;
end;

{ The time in Zone (a name of Sys.TimeZones; the system's when it has
  no such zone) as the clock shows it. }
function ZoneClockText(const Zone: string): string;
var
  Found: PTimeZone;
  Local: TLocalTime;
  Hour: LongInt;
begin
  Found := FindTimeZone(PChar(Zone));
  if Found = nil then
    Exit('?');
  DecodeTimeInZone(Found, CurrentTime, Local);
  if ClockFormat = ClockTwentyFourHours then
    Exit(Format('%.2d:%.2d', [Local.DateTime.Hour, Local.DateTime.Minute]));
  Hour := Local.DateTime.Hour mod 12;
  if Hour = 0 then
    Hour := 12;
  if Local.DateTime.Hour < 12 then
    Result := Format('%d:%.2d AM', [Hour, Local.DateTime.Minute])
  else
    Result := Format('%d:%.2d PM', [Hour, Local.DateTime.Minute]);
end;

procedure TCalendarFlyout.Refresh;
var
  Local: TLocalTime;
  Index: LongInt;
  Today: TCalendarDate;
begin
  DecodeLocalTime(CurrentTime, Local);
  Today.Year := Local.DateTime.Year;
  Today.Month := Local.DateTime.Month;
  Today.Day := Local.DateTime.Day;
  FTime.Text := Format('%s:%.2d', [ClockText, Local.DateTime.Second]);
  if ClockFormat = ClockTwelveHours then
    FTime.Text := ClockText;
  FDate.Text := Format('%s, %d %s %d', [DayNames[DayOfWeekOf(Today)], Today.Day, MonthNames[Today.Month],
    Today.Year]);
  for Index := 0 to High(FClockLabels) do
    FClockLabels[Index].Text := FClockCaptions[Index] + ': ' + ZoneClockText(FClockZones[Index]);
end;

procedure TCalendarFlyout.Open;
var
  Index: LongInt;
begin
  Popup;
  StartTimer(RefreshTimer, 1000);
  Say('calendar-flyout');
  for Index := 0 to High(FClockZones) do
    Say('calendar-clock ' + FClockCaptions[Index] + ' ' + ZoneClockText(FClockZones[Index]));
end;

procedure TCalendarFlyout.TimerFired(TimerId: LongWord);
begin
  if TimerId = RefreshTimer then
    Refresh
  else
    inherited TimerFired(TimerId);
end;

procedure TCalendarFlyout.SettingsClicked(Sender: TControl);
begin
  Dismiss;
  StartCommand('controlpanel', 'datetime', 'Control Panel');
end;

{ Escape closes it, as it closes a menu. }
procedure TCalendarFlyout.KeyDown(Code, Character, Modifiers: LongWord);
begin
  if Code = KeyEscape then
    Dismiss
  else
    inherited KeyDown(Code, Character, Modifiers);
end;

end.
