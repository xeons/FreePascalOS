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
  The Power page: the power profile (Performance, Balanced, Power
  saver, each with what it does), the batteries (level, charging or
  not, the time left), how the processors' clocks are driven (the
  driver the kernel uses, the level asked for and the clock rate it
  means, what the processor is rated for, a thermal ceiling) and, for
  an administrator, the range the processors' speed is held within.
  Below, what the power button and sleep do (the lid's action and the
  battery's charge limit are the Laptop page's).

  The profile is anyone's to choose (the system settings service sets
  and keeps it, as powerstat --profile does); the limits are an
  administrator's (ControlPanel's Administrator: the password asked
  once). The figures move on every second.
}
unit ControlPanel.PowerPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Toggles,
  Controls.NumericUpDown,
  ControlPanel.Pages;

type
  TPowerPage = class(TSettingsPage)
  private
    FProfiles: array[PowerProfilePerformance..PowerProfilePowerSaver] of TRadioButton;
    FBattery: TLabel;
    FDriver: TLabel;
    FClock: TLabel;
    FRated: TLabel;
    FCeiling: TLabel;
    FLimited: TCheckBox;
    FMinimum: TNumericUpDown;
    FMaximum: TNumericUpDown;
    FLimitNote: TLabel;
    FLoadedProfile: LongWord;
    FLoadedMinimum: LongWord;
    FLoadedMaximum: LongWord;
    FLimitsEdited: Boolean;
    function AddLabel(ATop, ALeft, AWidth: LongInt; const ACaption: string; Bold: Boolean = False): TLabel;
    function ChosenProfile: LongWord;
    procedure LimitsEdited(Sender: TControl);
    procedure LimitedChanged(Sender: TControl);
    procedure ShowFigures;
    function ApplyProfile: Boolean;
    function ApplyLimits: Boolean;
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    function SettingsGroups: TStringArray; override;
    function Apply: Boolean; override;
    procedure TellPlaces; override;
    procedure Tick; override;
  end;

implementation

uses
  Sys.Power,
  Sys.Processors,
  Sys.SystemSettings,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  SystemPanels.SchedulingText,
  ControlPanel.Report;

const
  ProfileTop = 26;
  ProfileRowHeight = 34;
  BatteryTop = ProfileTop + 3 * ProfileRowHeight + 2;
  SpeedTop = BatteryTop + 24;
  LimitTop = SpeedTop + 5 * 17 + 4;
  ButtonsTop = LimitTop + 46;
  ValueLeft = PageMargin + 100;

function TPowerPage.AddLabel(ATop, ALeft, AWidth: LongInt; const ACaption: string; Bold: Boolean): TLabel;
var
  Font: TControlFont;
begin
  Result := TLabel.Create(Self);
  Result.ShowsMnemonic := False;
  Result.Text := ACaption;
  Result.SetBounds(ALeft, ATop, AWidth, 17);
  { One that reaches the right margin takes the width there is. }
  if ALeft + AWidth = PageWidth - PageMargin then
  begin
    Result.Anchors := StretchAcross;
    { Text from the hardware (a driver's name, a battery's state) may be
      long: it wraps, moving the rows below down. }
    Result.WordWrap := True;
  end;
  if Bold then
  begin
    Font := Result.OwnFont;
    Font.Bold := True;
    Result.OwnFont := Font;
  end;
end;

constructor TPowerPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
const
  Captions: array[PowerProfilePerformance..PowerProfilePowerSaver] of string = ('&Performance', '&Balanced',
    'Power &saver');
var
  Profile: LongWord;
  Top: LongInt;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  SetDesignSize(PageWidth, ButtonsTop + 34 + 17 + PageMargin);
  for Profile := PowerProfilePerformance to PowerProfilePowerSaver do
  begin
    Top := ProfileTop + LongInt(Profile) * ProfileRowHeight;
    FProfiles[Profile] := TRadioButton.Create(Self);
    FProfiles[Profile].Text := Captions[Profile];
    FProfiles[Profile].SetBounds(PageMargin, Top, 200, 18);
    FProfiles[Profile].OnChange := @ControlChanged;
    AddLabel(Top + 16, PageMargin + 22, PageWidth - 2 * PageMargin - 22, PowerProfileExplanation(Profile));
  end;
  AddLabel(BatteryTop, PageMargin, 100, 'Battery:', True);
  FBattery := AddLabel(BatteryTop, ValueLeft, PageWidth - ValueLeft - PageMargin, '');
  AddLabel(SpeedTop, PageMargin, 200, 'Processor speed', True);
  AddLabel(SpeedTop + 17, PageMargin + 8, 100, 'Driven by:');
  FDriver := AddLabel(SpeedTop + 17, ValueLeft, PageWidth - ValueLeft - PageMargin, '');
  AddLabel(SpeedTop + 34, PageMargin + 8, 100, 'Now:');
  FClock := AddLabel(SpeedTop + 34, ValueLeft, PageWidth - ValueLeft - PageMargin, '');
  AddLabel(SpeedTop + 51, PageMargin + 8, 100, 'Rated:');
  FRated := AddLabel(SpeedTop + 51, ValueLeft, PageWidth - ValueLeft - PageMargin, '');
  AddLabel(SpeedTop + 68, PageMargin + 8, 100, 'Temperature:');
  FCeiling := AddLabel(SpeedTop + 68, ValueLeft, PageWidth - ValueLeft - PageMargin, '');
  FLimited := TCheckBox.Create(Self);
  FLimited.Text := '&Hold the speed between';
  FLimited.SetBounds(PageMargin, LimitTop + 2, 170, 18);
  FLimited.OnChange := @LimitedChanged;
  FMinimum := TNumericUpDown.Create(Self);
  FMinimum.SetBounds(PageMargin + 176, LimitTop, 64, RowHeight);
  FMinimum.SetRange(0, 100);
  FMinimum.Increment := 5;
  FMinimum.OnValueChanged := @LimitsEdited;
  AddLabel(LimitTop + 3, PageMargin + 244, 40, '% and');
  FMaximum := TNumericUpDown.Create(Self);
  FMaximum.SetBounds(PageMargin + 286, LimitTop, 64, RowHeight);
  FMaximum.SetRange(0, 100);
  FMaximum.Increment := 5;
  FMaximum.OnValueChanged := @LimitsEdited;
  AddLabel(LimitTop + 3, PageMargin + 354, 80, '% (admin)');
  FLimitNote := AddLabel(LimitTop + 23, PageMargin + 22, PageWidth - 2 * PageMargin - 22, '');
  AddLabel(ButtonsTop, PageMargin, 200, 'Buttons and sleep', True);
  AddLabel(ButtonsTop + 17, PageMargin + 8, PageWidth - 2 * PageMargin - 8,
    'The power button shuts the computer down. Sleep (suspend to RAM) is on the');
  AddLabel(ButtonsTop + 34, PageMargin + 8, PageWidth - 2 * PageMargin - 8,
    'Start menu; the lid and the charge limit are on the Laptop page.');
end;

function TPowerPage.PageName: string;
begin
  Result := 'power';
end;

function TPowerPage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := 'Power';
end;

function TPowerPage.ChosenProfile: LongWord;
var
  Profile: LongWord;
begin
  Result := PowerProfileBalanced;
  for Profile := PowerProfilePerformance to PowerProfilePowerSaver do
    if FProfiles[Profile].Checked then
      Result := Profile;
end;

procedure TPowerPage.LimitsEdited(Sender: TControl);
begin
  FLimitsEdited := True;
  MarkModified;
end;

procedure TPowerPage.LimitedChanged(Sender: TControl);
begin
  FMinimum.Enabled := FLimited.Checked;
  FMaximum.Enabled := FLimited.Checked;
  LimitsEdited(Sender);
end;

{ "1 h 05 min", "12 min". }
function DurationText(Hours: Double): string;
var
  Minutes: LongInt;
begin
  Minutes := Round(Hours * 60);
  if Minutes >= 60 then
    Result := Format('%d h %.2d min', [Minutes div 60, Minutes mod 60])
  else
    Result := IntToStr(Minutes) + ' min';
end;

function BatteryText(const Batteries: TBatteryArray): string;
var
  Index: Integer;
  Battery: TAbiBattery;
  Part: string;
begin
  Result := '';
  for Index := 0 to High(Batteries) do
  begin
    Battery := Batteries[Index];
    if Battery.Present = 0 then
      Continue;
    if Battery.Percent <> BatteryValueUnknown then
      Part := IntToStr(Battery.Percent) + '%'
    else
      Part := 'level not known';
    if (Battery.State and BatteryCharging) <> 0 then
    begin
      Part := Part + ', charging';
      if (Battery.PresentRate <> BatteryValueUnknown) and (Battery.PresentRate > 0) and
         (Battery.FullChargeCapacity <> BatteryValueUnknown) and (Battery.RemainingCapacity <> BatteryValueUnknown) and
         (Battery.FullChargeCapacity > Battery.RemainingCapacity) then
        Part := Part + ', full in ' + DurationText((Battery.FullChargeCapacity - Battery.RemainingCapacity) /
          Battery.PresentRate);
    end
    else if (Battery.State and BatteryDischarging) <> 0 then
    begin
      Part := Part + ', on battery';
      if (Battery.PresentRate <> BatteryValueUnknown) and (Battery.PresentRate > 0) and
         (Battery.RemainingCapacity <> BatteryValueUnknown) then
        Part := Part + ', ' + DurationText(Battery.RemainingCapacity / Battery.PresentRate) + ' left';
    end
    else
      Part := Part + ', plugged in';
    if (Battery.State and BatteryCritical) <> 0 then
      Part := Part + ' (critical)';
    if Result <> '' then
      Result := Result + '; ';
    Result := Result + Part;
  end;
  if Result = '' then
    Result := 'none (the computer runs on mains power)';
end;

procedure TPowerPage.ShowFigures;
var
  Control: TAbiPerformanceControl;
  Performances: TProcessorPerformanceArray;
  Index: Integer;
  Requested, Applied, Online: LongWord;
  Top: LongWord;
  Line: string;
begin
  FBattery.Text := BatteryText(ListBatteries);
  if not GetPerformanceControl(Control) then
  begin
    FDriver.Text := 'not known';
    Exit;
  end;
  Line := StrPas(@Control.Driver[0]);
  if (Control.Flags and PerformanceControlDriven) = 0 then
    Line := 'none (the machine sets its own clock)';
  FDriver.Text := Line;
  Performances := GetProcessorPerformances;
  Requested := 0;
  Applied := 0;
  Online := 0;
  for Index := 0 to High(Performances) do
    if Performances[Index].Online <> 0 then
    begin
      Inc(Online);
      Requested := Requested + Performances[Index].RequestedLevel;
      if Performances[Index].AppliedLevel > Applied then
        Applied := Performances[Index].AppliedLevel;
    end;
  if Online > 0 then
    Requested := Requested div Online;
  Top := Control.ClockMaximumMegahertz;
  if Top = 0 then
    Top := Control.MaximumMegahertz;
  Line := IntToStr(LevelPercent(Requested)) + '% of the clock range asked for on average';
  if (Control.Flags and PerformanceControlDriven) <> 0 then
  begin
    Line := Line + ', ' + IntToStr(LevelPercent(Applied)) + '% the highest set';
    if Top > 0 then
      Line := Line + ' (' + MegahertzText(Applied * Top div PerformanceLevelScale) + ')';
  end;
  FClock.Text := Line;
  if Control.BaseMegahertz > 0 then
    Line := 'base ' + MegahertzText(Control.BaseMegahertz) + ', up to ' + MegahertzText(Control.MaximumMegahertz)
  else if Control.ClockMaximumMegahertz > 0 then
    Line := MegahertzText(Control.ClockMinimumMegahertz) + ' to ' + MegahertzText(Control.ClockMaximumMegahertz)
  else
    Line := 'the processor does not say';
  FRated.Text := Line;
  if (Control.Flags and PerformanceControlThermalCeiling) <> 0 then
    FCeiling.Text := 'too warm: held at ' + IntToStr(LevelPercent(Control.CeilingLevel)) + '% at most'
  else
    FCeiling.Text := 'not holding the processors back';
end;

procedure TPowerPage.LoadSettings;
var
  Profile: Int64;
  Control: TAbiPerformanceControl;
  Driven: Boolean;
begin
  Profile := GetPowerProfile;
  if Profile < 0 then
    Profile := PowerProfileBalanced;
  FLoadedProfile := LongWord(Profile);
  FProfiles[FLoadedProfile].Checked := True;
  FLoadedMinimum := 0;
  FLoadedMaximum := PerformanceLevelScale;
  Driven := False;
  if GetPerformanceControl(Control) then
  begin
    FLoadedMinimum := Control.MinimumLevel;
    FLoadedMaximum := Control.MaximumLevel;
    Driven := (Control.Flags and PerformanceControlDriven) <> 0;
  end;
  FLimited.Checked := (FLoadedMinimum > 0) or (FLoadedMaximum < PerformanceLevelScale);
  FMinimum.Value := LevelPercent(FLoadedMinimum);
  FMaximum.Value := LevelPercent(FLoadedMaximum);
  FMinimum.Enabled := FLimited.Checked;
  FMaximum.Enabled := FLimited.Checked;
  if Driven then
    FLimitNote.Text := 'Every processor''s clock request is held in this range.'
  else
    FLimitNote.Text := 'No clock driver here: the range waits for one.';
  FLimitsEdited := False;
  ShowFigures;
end;

function TPowerPage.ApplyProfile: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Profile: LongWord;
begin
  Profile := ChosenProfile;
  Request := NewSystemSettingsRequest(SystemRequestSetPowerProfile);
  Request.Profile := Profile;
  Error := SendAsAnyone(Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FLoadedProfile := Profile;
    Say('applied power-profile ' + PowerProfileName(Profile));
  end
  else
    ShowMessageBox('Power', 'The power profile could not be changed.'#10 + RefusalText(Error), MessageOk, SignError,
      Window);
end;

function TPowerPage.ApplyLimits: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Minimum, Maximum: LongWord;
begin
  Minimum := 0;
  Maximum := PerformanceLevelScale;
  if FLimited.Checked then
  begin
    Minimum := LevelForPercent(FMinimum.IntegerValue);
    Maximum := LevelForPercent(FMaximum.IntegerValue);
  end;
  if Minimum > Maximum then
  begin
    ShowMessageBox('Power', 'The lowest speed must not be above the highest.', MessageOk, SignError, Window);
    Exit(False);
  end;
  Request := NewSystemSettingsRequest(SystemRequestSetPerformanceLimits);
  Request.MinimumLevel := Minimum;
  Request.MaximumLevel := Maximum;
  Error := SendAsAdministrator(Window, Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FLoadedMinimum := Minimum;
    FLoadedMaximum := Maximum;
    FLimitsEdited := False;
    Say(Format('applied performance-limits %d %d', [Minimum, Maximum]));
  end
  else if Error <> ErrorInterrupted then
    ShowMessageBox('Power', 'The speed range could not be set.'#10 + RefusalText(Error), MessageOk, SignError, Window);
end;

function TPowerPage.Apply: Boolean;
begin
  Result := True;
  if ChosenProfile <> FLoadedProfile then
    Result := ApplyProfile;
  if Result and FLimitsEdited then
    Result := ApplyLimits;
  if Result then
  begin
    inherited Apply;
    ShowFigures;
  end;
end;

procedure TPowerPage.Tick;
begin
  ShowFigures;
end;

procedure TPowerPage.TellPlaces;
var
  Profile: LongWord;
begin
  for Profile := PowerProfilePerformance to PowerProfilePowerSaver do
    SayControlPlace('power-' + PowerProfileName(Profile), Window, FProfiles[Profile]);
  SayControlPlace('power-limited', Window, FLimited);
  Say('power-driver ' + FDriver.Text);
  Say('power-battery ' + FBattery.Text);
end;

end.
