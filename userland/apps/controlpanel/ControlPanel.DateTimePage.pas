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
  The Date and Time page: the time now, in the system's zone; the time
  zone, from the database (Sys.TimeZones, each with its offset now);
  the date and time, to set the clock; whether the time is set
  automatically (TimeSync/Enabled: the timesync service, on by default)
  and whether the hardware clock keeps local time, for a machine that
  starts Windows too (Time/HardwareClockLocalTime).

  The date and time pickers (the date's with a calendar that drops
  down) follow the clock until one is edited; what they show is a local
  time of the zone chosen above. Every change is
  root's: applying sends them to the system settings service as an
  administrator (SystemPanels.Administrator asks for the password once).
}
unit ControlPanel.DateTimePage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.ListBox,
  Controls.DateTimePicker,
  Controls.Toggles,
  Sys.TimeZones,
  ControlPanel.Pages;

type
  TDateTimePage = class(TSettingsPage)
  private
    FNow: TLabel;
    FZones: TListBox;
    FDateBox: TDateTimePicker;
    FTimeBox: TDateTimePicker;
    FAutomatic: TCheckBox;
    FLocalHardwareClock: TCheckBox;
    FLoadedAutomatic: Boolean;
    FLoadedLocalHardwareClock: Boolean;
    FLoadedZone: PTimeZone;
    FClockEdited: Boolean;
    FFillingClock: Boolean;
    procedure ClockEdited(Sender: TControl);
    procedure ShowNow;
    procedure FillClockBoxes;
    function ClockBoxesInUse: Boolean;
    function ChosenZone: PTimeZone;
    function ApplyZone(Zone: PTimeZone): Boolean;
    function ApplyClock(Zone: PTimeZone): Boolean;
    function ApplyChoice(Code: LongWord; Value: Boolean; const ReportName, What: string): Boolean;
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    function SettingsGroups: TStringArray; override;
    function Apply: Boolean; override;
    procedure TellPlaces; override;
    { Every second: the time shown moves on. }
    procedure Tick; override;
  end;

implementation

uses
  Abi.SystemCalls,
  Runtime.Time,
  Sys.Time,
  Sys.LocalTime,
  Sys.SystemSettings,
  Configuration.Settings,
  Configuration.Locations,
  Windowing.Connection,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  ControlPanel.Report;

const
  ControlLeft = PageMargin + LabelWidth;

function OffsetText(Offset: LongInt): string;
var
  Digits: string;
begin
  Digits := FormatUtcOffset(Offset);
  { +0100 as UTC+01:00, as people read it. }
  Result := 'UTC' + Copy(Digits, 1, 3) + ':' + Copy(Digits, 4, 2);
end;

constructor TDateTimePage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Caption: TLabel;
  Index: LongInt;
  Zone: PTimeZone;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  { Made as tall as what is on it: the list of zones takes what more
    there is. }
  SetDesignSize(PageWidth, 356);
  FNow := TLabel.Create(Self);
  FNow.ShowsMnemonic := False;
  FNow.SetBounds(PageMargin, 28, PageWidth - 2 * PageMargin, 18);
  FNow.Anchors := StretchAcross;
  Caption := TLabel.Create(Self);
  Caption.Text := 'Time &zone:';
  Caption.SetBounds(PageMargin, 62, LabelWidth - 6, 18);
  FZones := TListBox.Create(Self);
  FZones.SetBounds(ControlLeft, 60, PageWidth - ControlLeft - PageMargin, 170);
  FZones.Anchors := StretchBoth;
  for Index := 0 to TimeZoneCount - 1 do
  begin
    Zone := TimeZoneAt(Index);
    FZones.Items.Add(Format('%s  (%s)', [Zone^.Name, OffsetText(ZoneOffsetAt(Zone, CurrentTime).Offset)]));
  end;
  FZones.OnChange := @ControlChanged;
  Caption := TLabel.Create(Self);
  Caption.Text := '&Date:';
  Caption.SetBounds(PageMargin, 246, LabelWidth - 6, 18);
  Caption.Anchors := KeepBottomLeft;
  FDateBox := TDateTimePicker.Create(Self);
  FDateBox.Kind := DateTimeKindDate;
  FDateBox.SetBounds(ControlLeft, 244, 110, 22);
  FDateBox.Anchors := KeepBottomLeft;
  FDateBox.OnChange := @ClockEdited;
  Caption := TLabel.Create(Self);
  Caption.Text := 'T&ime:';
  Caption.SetBounds(ControlLeft + 124, 246, 40, 18);
  Caption.Anchors := KeepBottomLeft;
  FTimeBox := TDateTimePicker.Create(Self);
  FTimeBox.Kind := DateTimeKindTime;
  FTimeBox.Format := DateTimeFormatLong;
  FTimeBox.SetBounds(ControlLeft + 166, 244, 90, 22);
  FTimeBox.Anchors := KeepBottomLeft;
  FTimeBox.OnChange := @ClockEdited;
  Caption := TLabel.Create(Self);
  Caption.ShowsMnemonic := False;
  Caption.Text := 'Local time in the zone chosen above.';
  Caption.SetBounds(ControlLeft, 272, PageWidth - ControlLeft - PageMargin, 18);
  Caption.Anchors := StretchAcrossBottom;
  FAutomatic := TCheckBox.Create(Self);
  FAutomatic.Text := 'Set the time a&utomatically (from time servers on the Internet)';
  FAutomatic.SetBounds(PageMargin, 300, PageWidth - 2 * PageMargin, 20);
  FAutomatic.Anchors := StretchAcrossBottom;
  FAutomatic.OnChange := @ControlChanged;
  FLocalHardwareClock := TCheckBox.Create(Self);
  FLocalHardwareClock.Text := 'The &hardware clock keeps local time (for dual boot with Windows)';
  FLocalHardwareClock.SetBounds(PageMargin, 326, PageWidth - 2 * PageMargin, 20);
  FLocalHardwareClock.Anchors := StretchAcrossBottom;
  FLocalHardwareClock.OnChange := @ControlChanged;
end;

function TDateTimePage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := 'Time';
  Result[1] := 'TimeSync';
end;

function TDateTimePage.PageName: string;
begin
  Result := 'datetime';
end;

function TDateTimePage.ChosenZone: PTimeZone;
begin
  Result := TimeZoneAt(FZones.ItemIndex);
  if Result = nil then
    Result := SystemTimeZone;
end;

procedure TDateTimePage.ShowNow;
var
  Local: TLocalTime;
  Moment: TDateTime;
begin
  DecodeTimeInZone(SystemTimeZone, CurrentTime, Local);
  Moment := Local.DateTime;
  FNow.Text := Format('%s %.4d-%.2d-%.2d %.2d:%.2d:%.2d %s (%s)', [DayName(Moment.DayOfWeek), Moment.Year,
    Moment.Month, Moment.Day, Moment.Hour, Moment.Minute, Moment.Second, Local.Abbreviation,
    OffsetText(Local.Offset)]);
end;

procedure TDateTimePage.FillClockBoxes;
begin
  FFillingClock := True;
  FDateBox.TimeZone := ChosenZone;
  FDateBox.SetToNow;
  FTimeBox.TimeZone := ChosenZone;
  FTimeBox.SetToNow;
  FFillingClock := False;
end;

function TDateTimePage.ClockBoxesInUse: Boolean;
begin
  Result := FDateBox.Focused or FTimeBox.Focused or FDateBox.DroppedDown;
end;

procedure TDateTimePage.ClockEdited(Sender: TControl);
begin
  if FFillingClock then
    Exit;
  FClockEdited := True;
  MarkModified;
end;

procedure TDateTimePage.Tick;
begin
  ShowNow;
  if not FClockEdited and not ClockBoxesInUse then
    FillClockBoxes;
end;

procedure TDateTimePage.LoadSettings;
var
  Index: LongInt;
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  try
    FLoadedAutomatic := Store.ReadBoolean('TimeSync/Enabled', True);
    FLoadedLocalHardwareClock := Store.ReadBoolean('Time/HardwareClockLocalTime', False);
  finally
    Store.Free;
  end;
  FAutomatic.Checked := FLoadedAutomatic;
  FLocalHardwareClock.Checked := FLoadedLocalHardwareClock;
  FLoadedZone := SystemTimeZone;
  for Index := 0 to TimeZoneCount - 1 do
    if TimeZoneAt(Index) = FLoadedZone then
      FZones.ItemIndex := Index;
  FClockEdited := False;
  ShowNow;
  FillClockBoxes;
end;

function TDateTimePage.ApplyZone(Zone: PTimeZone): Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetTimeZone);
  SetRequestText(Request.Text, Zone^.Name);
  Error := SendAsAdministrator(Window, Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FLoadedZone := Zone;
    Say('applied time-zone ' + string(Zone^.Name));
  end
  else if Error <> ErrorInterrupted then
    ShowMessageBox('Date and Time', 'The time zone could not be changed. ' + RefusalText(Error), MessageOk,
      SignError, Window);
end;

function TDateTimePage.ApplyClock(Zone: PTimeZone): Boolean;
var
  Year, Month, Day, Hour, Minute, Second: LongInt;
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Year := FDateBox.Date.Year;
  Month := FDateBox.Date.Month;
  Day := FDateBox.Date.Day;
  Hour := FTimeBox.Value.Hour;
  Minute := FTimeBox.Value.Minute;
  Second := FTimeBox.Value.Second;
  Request := NewSystemSettingsRequest(SystemRequestSetClock);
  Request.Time := ZoneLocalTimeToUnixTime(Zone, Year, Month, Day, Hour, Minute, Second);
  Error := SendAsAdministrator(Window, Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FClockEdited := False;
    Say(Format('applied clock %.4d-%.2d-%.2d %.2d:%.2d:%.2d', [Year, Month, Day, Hour, Minute, Second]));
  end
  else if Error <> ErrorInterrupted then
    ShowMessageBox('Date and Time', 'The date and time could not be set. ' + RefusalText(Error), MessageOk,
      SignError, Window);
end;

{ ReportName names the change in the report; What in a refusal's message. }
function TDateTimePage.ApplyChoice(Code: LongWord; Value: Boolean; const ReportName, What: string): Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(Code);
  Request.PlatformValue := Ord(Value);
  Error := SendAsAdministrator(Window, Request);
  Result := Error = ErrorNone;
  if Result then
    Say(Format('applied %s %s', [ReportName, BoolToStr(Value, 'on', 'off')]))
  else if Error <> ErrorInterrupted then
    ShowMessageBox('Date and Time', What + ' could not be changed. ' + RefusalText(Error), MessageOk, SignError,
      Window);
end;

function TDateTimePage.Apply: Boolean;
var
  Zone: PTimeZone;
begin
  Result := True;
  Zone := ChosenZone;
  if Zone <> FLoadedZone then
    Result := ApplyZone(Zone);
  { The hardware clock's setting before the clock: a clock set by hand
    is written in the right offset. }
  if Result and (FLocalHardwareClock.Checked <> FLoadedLocalHardwareClock) then
  begin
    Result := ApplyChoice(SystemRequestSetHardwareClockLocalTime, FLocalHardwareClock.Checked,
      'hardware-clock-local-time', 'What the hardware clock keeps');
    if Result then
      FLoadedLocalHardwareClock := FLocalHardwareClock.Checked;
  end;
  if Result and (FAutomatic.Checked <> FLoadedAutomatic) then
  begin
    Result := ApplyChoice(SystemRequestSetTimeSync, FAutomatic.Checked, 'time-sync',
      'Setting the time automatically');
    if Result then
      FLoadedAutomatic := FAutomatic.Checked;
  end;
  if Result and FClockEdited then
    Result := ApplyClock(Zone);
  if Result then
  begin
    inherited Apply;
    ShowNow;
    FillClockBoxes;
  end;
end;

procedure TDateTimePage.TellPlaces;
begin
  SayControlPlace('datetime-zones', Window, FZones);
  SayControlPlace('datetime-date', Window, FDateBox);
  SayControlPlace('datetime-time', Window, FTimeBox);
  SayControlPlace('datetime-automatic', Window, FAutomatic);
  SayControlPlace('datetime-hardware-clock', Window, FLocalHardwareClock);
end;

end.
