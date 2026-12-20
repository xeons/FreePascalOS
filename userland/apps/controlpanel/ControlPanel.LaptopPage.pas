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
  The Laptop page: what a laptop's platform tells (Sys.Platform) and the
  settings it has.

    Battery health     the battery's last full charge against its design
                       capacity and its charge cycles, as the embedded
                       controller tells them
    Charge limit       where the battery stops charging (50-100%: a
                       battery kept below full lasts longer); anyone's
                       to set, kept and set again at every boot
    When the lid is closed   sleep (or the display off where the machine
                       cannot sleep), turn the display off, or nothing;
                       anyone's, kept
    Keyboard backlight the keyboard modules' (or the embedded
                       controller's) light, 0-100%; anyone's, kept
    USB-C ports        what each port has (a charger and its power, a
                       device it powers, DisplayPort, USB4), the power
                       the chargers give, and how the last sleep went
    Fans and temperatures    each fan's speed and each sensor's reading,
                       moving every second; the fans can be set by hand
                       (an administrator's, for this boot only: they
                       go back to automatic at the next)
    The lid, the power adapter and the embedded controller's firmware.

  Without a lid, a controller or a battery the rows say so and their
  controls are off.
}
unit ControlPanel.LaptopPage;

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
  Controls.ComboBox,
  Controls.Slider,
  Controls.NumericUpDown,
  ControlPanel.Pages;

type
  TLaptopPage = class(TSettingsPage)
  private
    FHealth: TLabel;
    FChargeLimit: TSlider;
    FChargeLimitValue: TLabel;
    FLidAction: TComboBox;
    FKeyboardLight: TSlider;
    FKeyboardLightValue: TLabel;
    FPorts: TLabel;
    FStatus: TLabel;
    FController: TLabel;
    FSensors: TLabel;
    FManualFans: TCheckBox;
    FFanDuty: TNumericUpDown;
    FLoadedLimit: LongInt;
    FLoadedAction: LongInt;
    FLoadedManual: Boolean;
    FLoadedDuty: LongInt;
    FLoadedKeyboardLight: LongInt;
    function AddLabel(ATop, ALeft, AWidth: LongInt; const ACaption: string; Bold: Boolean = False): TLabel;
    procedure LimitMoved(Sender: TControl);
    procedure KeyboardLightMoved(Sender: TControl);
    function ApplyKeyboardLight: Boolean;
    procedure ManualChanged(Sender: TControl);
    procedure ShowFigures;
    function ApplyLimit: Boolean;
    function ApplyLidAction: Boolean;
    function ApplyFans: Boolean;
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
  Sys.Platform,
  Sys.SystemSettings,
  Controls.Text,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  ControlPanel.Report;

const
  HealthTop = 26;
  LimitTop = HealthTop + 30;
  LidTop = LimitTop + 46;
  KeyboardTop = LidTop + 34;
  StatusTop = KeyboardTop + 46;
  PortsTop = StatusTop + 46;
  PortLines = 6;
  SensorsTop = PortsTop + 20 + PortLines * 15 + 6;
  SensorLines = 12;
  FansTop = SensorsTop + 20 + SensorLines * 15 + 6;
  ValueLeft = PageMargin + 150;
  { The lid actions in the list's order. }
  LidActionChoices: array[0..2] of LongWord = (LidActionSuspend, LidActionBlank, LidActionNothing);

function TLaptopPage.AddLabel(ATop, ALeft, AWidth: LongInt; const ACaption: string; Bold: Boolean): TLabel;
var
  Font: TControlFont;
begin
  Result := TLabel.Create(Self);
  Result.ShowsMnemonic := False;
  Result.Text := ACaption;
  Result.SetBounds(ALeft, ATop, AWidth, 17);
  if ALeft + AWidth = PageWidth - PageMargin then
  begin
    Result.Anchors := StretchAcross;
    Result.WordWrap := True;
  end;
  if Bold then
  begin
    Font := Result.OwnFont;
    Font.Bold := True;
    Result.OwnFont := Font;
  end;
end;

constructor TLaptopPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Caption: TLabel;
  Index: LongInt;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  SetDesignSize(PageWidth, FansTop + RowHeight + PageMargin);
  AddLabel(HealthTop - 20, PageMargin, 200, 'Battery', True);
  AddLabel(HealthTop, PageMargin + 8, 140, 'Health:');
  FHealth := AddLabel(HealthTop, ValueLeft, PageWidth - ValueLeft - PageMargin, '');
  Caption := AddLabel(LimitTop + 6, PageMargin + 8, 140, 'Stop charging &at:');
  Caption.ShowsMnemonic := True;
  FChargeLimit := TSlider.Create(Self);
  FChargeLimit.SetBounds(ValueLeft, LimitTop, PageWidth - ValueLeft - PageMargin - 50, 30);
  FChargeLimit.Anchors := StretchAcross;
  FChargeLimit.SetRange(PlatformChargeLimitMinimum, 100);
  FChargeLimit.OnChange := @LimitMoved;
  FChargeLimitValue := TLabel.Create(Self);
  FChargeLimitValue.ShowsMnemonic := False;
  FChargeLimitValue.Alignment := AlignTextRight;
  FChargeLimitValue.SetBounds(PageWidth - PageMargin - 46, LimitTop + 6, 46, 18);
  FChargeLimitValue.Anchors := [akTop, akRight];
  Caption := AddLabel(LidTop + 3, PageMargin, 150, 'When the &lid is closed:');
  Caption.ShowsMnemonic := True;
  FLidAction := TComboBox.Create(Self);
  FLidAction.SetBounds(ValueLeft, LidTop, 200, 22);
  for Index := 0 to High(LidActionChoices) do
    FLidAction.Items.Add(LidActionText(LidActionChoices[Index]));
  FLidAction.OnChange := @ControlChanged;
  Caption := AddLabel(KeyboardTop + 6, PageMargin, 150, '&Keyboard backlight:');
  Caption.ShowsMnemonic := True;
  FKeyboardLight := TSlider.Create(Self);
  FKeyboardLight.SetBounds(ValueLeft, KeyboardTop, PageWidth - ValueLeft - PageMargin - 50, 30);
  FKeyboardLight.Anchors := StretchAcross;
  FKeyboardLight.SetRange(0, 100);
  FKeyboardLight.OnChange := @KeyboardLightMoved;
  FKeyboardLightValue := TLabel.Create(Self);
  FKeyboardLightValue.ShowsMnemonic := False;
  FKeyboardLightValue.Alignment := AlignTextRight;
  FKeyboardLightValue.SetBounds(PageWidth - PageMargin - 46, KeyboardTop + 6, 46, 18);
  FKeyboardLightValue.Anchors := [akTop, akRight];
  AddLabel(StatusTop - 4, PageMargin, 200, 'This computer', True);
  FStatus := AddLabel(StatusTop + 13, PageMargin + 8, PageWidth - 2 * PageMargin - 8, '');
  FController := AddLabel(StatusTop + 28, PageMargin + 8, PageWidth - 2 * PageMargin - 8, '');
  AddLabel(PortsTop, PageMargin, 200, 'USB-C ports and sleep', True);
  FPorts := TLabel.Create(Self);
  FPorts.ShowsMnemonic := False;
  FPorts.SetBounds(PageMargin + 8, PortsTop + 18, PageWidth - 2 * PageMargin - 8, PortLines * 15);
  FPorts.Anchors := StretchAcross;
  FPorts.WordWrap := True;
  AddLabel(SensorsTop, PageMargin, 200, 'Fans and temperatures', True);
  FSensors := TLabel.Create(Self);
  FSensors.ShowsMnemonic := False;
  FSensors.SetBounds(PageMargin + 8, SensorsTop + 18, PageWidth - 2 * PageMargin - 8, SensorLines * 15);
  FSensors.Anchors := StretchAcross;
  FSensors.WordWrap := True;
  FManualFans := TCheckBox.Create(Self);
  FManualFans.Text := 'Set the &fans by hand at';
  FManualFans.SetBounds(PageMargin, FansTop + 2, 170, 18);
  FManualFans.OnChange := @ManualChanged;
  FFanDuty := TNumericUpDown.Create(Self);
  FFanDuty.SetBounds(PageMargin + 176, FansTop, 64, RowHeight);
  FFanDuty.SetRange(0, 100);
  FFanDuty.Increment := 10;
  FFanDuty.OnValueChanged := @ControlChanged;
  AddLabel(FansTop + 3, PageMargin + 244, 200, '% (admin, until restart)');
end;

function TLaptopPage.PageName: string;
begin
  Result := 'laptop';
end;

function TLaptopPage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := 'Power';
  Result[1] := 'Display';
end;

procedure TLaptopPage.LimitMoved(Sender: TControl);
begin
  FChargeLimitValue.Text := IntToStr(FChargeLimit.Position) + '%';
  MarkModified;
end;

procedure TLaptopPage.KeyboardLightMoved(Sender: TControl);
begin
  FKeyboardLightValue.Text := IntToStr(FKeyboardLight.Position) + '%';
  MarkModified;
end;

procedure TLaptopPage.ManualChanged(Sender: TControl);
begin
  FFanDuty.Enabled := FManualFans.Checked and FManualFans.Enabled;
  MarkModified;
end;

function HealthText(constref State: TAbiPlatformState): string;
var
  Health: LongInt;
  UnitName: string;
begin
  Health := BatteryHealthPercent(State);
  if Health < 0 then
    Exit('not known (no embedded controller tells it)');
  { The controller's figures are in mAh (or 10 mWh for some batteries;
    the Framework's are mAh). }
  UnitName := 'mAh';
  Result := Format('%d%% of its design capacity (%d of %d %s)', [Health, State.BatteryFullCapacity,
    State.BatteryDesignCapacity, UnitName]);
  if (State.BatteryCycleCount <> BatteryValueUnknown) and (State.BatteryCycleCount > 0) then
    Result := Result + Format(', %d charge cycles', [State.BatteryCycleCount]);
end;

function SensorsText(constref State: TAbiPlatformState): string;
var
  Index: LongWord;
  Line: string;
begin
  Result := '';
  for Index := 0 to State.FanCount - 1 do
  begin
    if Index >= AbiPlatformFanCapacity then
      Break;
    Line := Format('Fan %d: %d rpm', [Index + 1, State.FanRpm[Index]]);
    if (State.Flags and PlatformFanManual) <> 0 then
      Line := Line + Format(' (set to %d%%)', [State.FanDuty[Index]]);
    Result := Result + Line + #10;
  end;
  for Index := 0 to State.SensorCount - 1 do
  begin
    if Index >= AbiPlatformSensorCapacity then
      Break;
    Result := Result + Format('%s: %s', [StrPas(@State.Sensors[Index].Name[0]),
      SensorTemperatureText(State.Sensors[Index].TemperatureMilliCelsius)]) + #10;
  end;
  if Result = '' then
    Result := 'None that the system can read here (the thermal zones are on the Power page''s Processor speed).'
  else
    SetLength(Result, Length(Result) - 1);
end;

function PortsText(constref State: TAbiPlatformState): string;
var
  Index: LongWord;
  Sleep: string;
begin
  Result := '';
  if (State.Flags and PlatformHasUsbCPorts) <> 0 then
  begin
    for Index := 0 to State.UsbCPortCount - 1 do
      if Index < AbiPlatformUsbCPortCapacity then
        Result := Result + UsbCPortText(Index, State.UsbCPorts[Index]) + #10;
    if State.ChargerInputMilliwatts > 0 then
      Result := Result + 'Chargers give ' + MilliwattsText(State.ChargerInputMilliwatts) + ' now.' + #10;
  end
  else
    Result := 'No USB-C port state (no embedded controller tells it).' + #10;
  Sleep := IdleSleepText(State);
  if (State.Flags and PlatformSuspendsToIdle) <> 0 then
  begin
    if Sleep = '' then
      Result := Result + 'Sleep: suspend to idle (modern standby); not used since start.'
    else
      Result := Result + 'Sleep: suspend to idle; last time ' + Sleep + '.';
  end
  else if (State.Flags and PlatformCanSuspend) <> 0 then
    Result := Result + 'Sleep: suspend to RAM (S3).'
  else
    Result := Result + 'Sleep: not available.';
end;

procedure TLaptopPage.ShowFigures;
var
  State: TAbiPlatformState;
  Line: string;
begin
  if GetPlatformState(State) <> ErrorNone then
  begin
    FHealth.Text := 'not known';
    FStatus.Text := 'The system does not tell this computer''s platform.';
    FController.Text := '';
    FSensors.Text := '';
    FPorts.Text := '';
    Exit;
  end;
  FPorts.Text := PortsText(State);
  { The keyboard's own keys move its light: shown unless being moved. }
  if ((State.Flags and PlatformHasKeyboardBacklight) <> 0) and not Modified and
     (LongInt(State.KeyboardBacklightPercent) <> FLoadedKeyboardLight) then
  begin
    FLoadedKeyboardLight := State.KeyboardBacklightPercent;
    FKeyboardLight.Position := FLoadedKeyboardLight;
    FKeyboardLightValue.Text := IntToStr(FLoadedKeyboardLight) + '%';
  end;
  FHealth.Text := HealthText(State);
  if (State.Flags and PlatformHasLid) <> 0 then
    Line := 'Lid ' + LidStateText(State.LidState)
  else
    Line := 'No lid';
  if (State.Flags and PlatformHasAdapter) <> 0 then
    Line := Line + ', ' + AdapterStateText(State.AdapterState)
  else
    Line := Line + ', no power adapter reported';
  if (State.Flags and PlatformHasBacklight) <> 0 then
    Line := Line + ', brightness ' + BacklightPercentText(State.BacklightLevel);
  FStatus.Text := Line + '.';
  if (State.Flags and PlatformHasController) <> 0 then
    FController.Text := Format('Embedded controller: %s, firmware %s', [StrPas(@State.ControllerName[0]),
      StrPas(@State.ControllerVersion[0])])
  else
    FController.Text := 'No embedded controller the system talks to.';
  FSensors.Text := SensorsText(State);
end;

procedure TLaptopPage.LoadSettings;
var
  State: TAbiPlatformState;
  Known: Boolean;
  Index: LongInt;
begin
  Known := GetPlatformState(State) = ErrorNone;
  if not Known then
    FillChar(State, SizeOf(State), 0);
  FChargeLimit.Enabled := (State.Flags and PlatformHasChargeLimit) <> 0;
  FLoadedLimit := 100;
  if FChargeLimit.Enabled and (State.ChargeLimitPercent >= PlatformChargeLimitMinimum) and
     (State.ChargeLimitPercent <= 100) then
    FLoadedLimit := State.ChargeLimitPercent;
  FChargeLimit.Position := FLoadedLimit;
  if FChargeLimit.Enabled then
    FChargeLimitValue.Text := IntToStr(FLoadedLimit) + '%'
  else
    FChargeLimitValue.Text := '-';
  FLidAction.Enabled := (State.Flags and PlatformHasLid) <> 0;
  FLoadedAction := 0;
  for Index := 0 to High(LidActionChoices) do
    if LidActionChoices[Index] = State.LidAction then
      FLoadedAction := Index;
  FLidAction.ItemIndex := FLoadedAction;
  FKeyboardLight.Enabled := (State.Flags and PlatformHasKeyboardBacklight) <> 0;
  FLoadedKeyboardLight := State.KeyboardBacklightPercent;
  FKeyboardLight.Position := FLoadedKeyboardLight;
  if FKeyboardLight.Enabled then
    FKeyboardLightValue.Text := IntToStr(FLoadedKeyboardLight) + '%'
  else
    FKeyboardLightValue.Text := '-';
  FManualFans.Enabled := ((State.Flags and PlatformHasController) <> 0) and (State.FanCount > 0);
  FLoadedManual := (State.Flags and PlatformFanManual) <> 0;
  FManualFans.Checked := FLoadedManual;
  FLoadedDuty := 50;
  if FLoadedManual then
    FLoadedDuty := State.FanDuty[0];
  FFanDuty.Value := FLoadedDuty;
  FFanDuty.Enabled := FManualFans.Checked and FManualFans.Enabled;
  ShowFigures;
end;

function TLaptopPage.ApplyLimit: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetChargeLimit);
  Request.PlatformValue := FChargeLimit.Position;
  Error := SendAsAnyone(Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FLoadedLimit := FChargeLimit.Position;
    Say(Format('applied charge-limit %d', [FLoadedLimit]));
  end
  else
    ShowMessageBox('Laptop', 'The charge limit could not be set.'#10 + RefusalText(Error), MessageOk, SignError,
      Window);
end;

function TLaptopPage.ApplyLidAction: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetLidAction);
  Request.PlatformValue := LidActionChoices[FLidAction.ItemIndex];
  Error := SendAsAnyone(Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FLoadedAction := FLidAction.ItemIndex;
    Say('applied lid-action ' + LidActionNames[LidActionChoices[FLoadedAction]]);
  end
  else
    ShowMessageBox('Laptop', 'What the lid does could not be changed.'#10 + RefusalText(Error), MessageOk,
      SignError, Window);
end;

function TLaptopPage.ApplyKeyboardLight: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetKeyboardBacklight);
  Request.PlatformValue := FKeyboardLight.Position;
  Error := SendAsAnyone(Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FLoadedKeyboardLight := FKeyboardLight.Position;
    Say(Format('applied keyboard-backlight %d', [FLoadedKeyboardLight]));
  end
  else
    ShowMessageBox('Laptop', 'The keyboard backlight could not be set.'#10 + RefusalText(Error), MessageOk,
      SignError, Window);
end;

function TLaptopPage.ApplyFans: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetFanDuty);
  if FManualFans.Checked then
    Request.PlatformValue := FFanDuty.IntegerValue
  else
    Request.PlatformValue := PlatformFanAutomatic;
  Error := SendAsAdministrator(Window, Request);
  Result := Error = ErrorNone;
  if Result then
  begin
    FLoadedManual := FManualFans.Checked;
    FLoadedDuty := FFanDuty.IntegerValue;
    Say('applied fans ' + BoolToStr(FLoadedManual, IntToStr(FLoadedDuty), 'automatic'));
  end
  else if Error <> ErrorInterrupted then
    ShowMessageBox('Laptop', 'The fans could not be set.'#10 + RefusalText(Error), MessageOk, SignError, Window);
end;

function TLaptopPage.Apply: Boolean;
begin
  Result := True;
  if FChargeLimit.Enabled and (FChargeLimit.Position <> FLoadedLimit) then
    Result := ApplyLimit;
  if Result and FLidAction.Enabled and (FLidAction.ItemIndex >= 0) and (FLidAction.ItemIndex <> FLoadedAction) then
    Result := ApplyLidAction;
  if Result and FKeyboardLight.Enabled and (FKeyboardLight.Position <> FLoadedKeyboardLight) then
    Result := ApplyKeyboardLight;
  if Result and FManualFans.Enabled and ((FManualFans.Checked <> FLoadedManual) or
     (FManualFans.Checked and (FFanDuty.IntegerValue <> FLoadedDuty))) then
    Result := ApplyFans;
  if Result then
  begin
    inherited Apply;
    ShowFigures;
  end;
end;

procedure TLaptopPage.Tick;
begin
  ShowFigures;
end;

procedure TLaptopPage.TellPlaces;
begin
  SayControlPlace('laptop-charge-limit', Window, FChargeLimit);
  SayControlPlace('laptop-lid-action', Window, FLidAction);
  SayControlPlace('laptop-keyboard-backlight', Window, FKeyboardLight);
  Say('laptop-ports ' + StringReplace(FPorts.Text, #10, ' | ', [rfReplaceAll]));
  Say('laptop-status ' + FStatus.Text);
  Say('laptop-controller ' + FController.Text);
end;

end.
