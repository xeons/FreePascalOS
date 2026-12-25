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
  The Display page: for each display, its resolution (one of its modes)
  and its scale (100% to 300%), through the display server
  (Windowing.Displays).

  Applying sets them for now and asks whether to keep them, with a
  countdown (ControlPanel.KeepSettingsDialog): kept, they are asked
  again with the server's DisplayRemember, which keeps them in the
  system's settings for the next start (a display's mode and scale are
  the machine's); otherwise they go back as they were.

  Below, a laptop panel's brightness (the kernel's backlight, Sys.Platform):
  the slider moves it at once, and letting go keeps it for the next boot
  through the system settings service (anyone may, as with the volume
  and the brightness keys). Without a backlight the slider is off and
  says so. With an ambient light sensor, "Adjust brightness to the
  light" (off by default) lets the kernel follow the light, and the
  sensor's reading is shown; the slider then sets the level relative to
  the light.

  A convertible's first display turns with the device in tablet mode
  (the display server's Server.AutoRotation, from its accelerometer):
  "Lock rotation" keeps it as it is, at once and for the next start
  (RequestSetRotationLock with DisplayRemember: Display/RotationLock);
  the rotate-lock key does the same. Without an accelerometer it is
  off and says so.
}
unit ControlPanel.DisplayPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.ComboBox,
  Controls.Slider,
  Controls.Toggles,
  ControlPanel.Pages;

type
  TDisplayMode = record
    Width: LongInt;
    Height: LongInt;
  end;

  TDisplayPage = class(TSettingsPage)
  private
    FDisplays: TComboBox;
    FModes: TComboBox;
    FScales: TComboBox;
    FDetails: TLabel;
    FBrightness: TSlider;
    FBrightnessValue: TLabel;
    FBacklight: TLabel;
    FAutomatic: TCheckBox;
    FAmbient: TLabel;
    FRotationLock: TCheckBox;
    FRotation: TLabel;
    FModeList: array of TDisplayMode;
    FLoadedMode: LongInt;
    FLoadedScale: LongInt;
    procedure DisplayChosen(Sender: TControl);
    procedure LoadDisplay;
    function DisplayNumber: LongInt;
    procedure SetDisplay(ModeIndex, ScaleIndex: LongInt; Remember: Boolean);
    procedure LoadBrightness;
    procedure BrightnessMoved(Sender: TControl);
    procedure BrightnessReleased(Sender: TControl);
    procedure AutomaticChanged(Sender: TControl);
    procedure LoadRotation;
    procedure RotationLockChanged(Sender: TControl);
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
  Abi.SystemCalls,
  Windowing.Protocol,
  Sys.Platform,
  Sys.SystemSettings,
  Controls.Text,
  SystemPanels.Administrator,
  Windowing.Connection,
  Windowing.Displays,
  ControlPanel.KeepSettingsDialog,
  ControlPanel.Report;

const
  ControlLeft = PageMargin + LabelWidth;
  ScaleCount = 9;
  ScalePercents: array[0..ScaleCount - 1] of LongInt = (100, 125, 150, 175, 200, 225, 250, 275, 300);
  BrightnessTop = 186;

constructor TDisplayPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Caption: TLabel;
  Index: LongInt;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  Caption := TLabel.Create(Self);
  Caption.Text := '&Display:';
  Caption.SetBounds(PageMargin, 32, LabelWidth - 6, 18);
  FDisplays := TComboBox.Create(Self);
  FDisplays.SetBounds(ControlLeft, 30, PageWidth - ControlLeft - PageMargin, 22);
  FDisplays.Anchors := StretchAcross;
  FDisplays.OnChange := @DisplayChosen;
  Caption := TLabel.Create(Self);
  Caption.Text := '&Resolution:';
  Caption.SetBounds(PageMargin, 72, LabelWidth - 6, 18);
  FModes := TComboBox.Create(Self);
  FModes.SetBounds(ControlLeft, 70, 160, 22);
  FModes.OnChange := @ControlChanged;
  Caption := TLabel.Create(Self);
  Caption.Text := '&Scale:';
  Caption.SetBounds(PageMargin, 112, LabelWidth - 6, 18);
  FScales := TComboBox.Create(Self);
  FScales.SetBounds(ControlLeft, 110, 160, 22);
  for Index := 0 to ScaleCount - 1 do
    FScales.Items.Add(IntToStr(ScalePercents[Index]) + '%');
  FScales.OnChange := @ControlChanged;
  FDetails := TLabel.Create(Self);
  FDetails.ShowsMnemonic := False;
  FDetails.SetBounds(ControlLeft, 146, PageWidth - ControlLeft - PageMargin, 18);
  FDetails.Anchors := StretchAcross;
  FDetails.WordWrap := True;
  Caption := TLabel.Create(Self);
  Caption.Text := '&Brightness:';
  Caption.SetBounds(PageMargin, BrightnessTop + 6, LabelWidth - 6, 18);
  FBrightness := TSlider.Create(Self);
  FBrightness.SetBounds(ControlLeft, BrightnessTop, PageWidth - ControlLeft - PageMargin - 50, 30);
  FBrightness.Anchors := StretchAcross;
  FBrightness.SetRange(0, 100);
  FBrightness.OnChange := @BrightnessMoved;
  FBrightness.OnRelease := @BrightnessReleased;
  FBrightnessValue := TLabel.Create(Self);
  FBrightnessValue.ShowsMnemonic := False;
  FBrightnessValue.Alignment := AlignTextRight;
  FBrightnessValue.SetBounds(PageWidth - PageMargin - 46, BrightnessTop + 6, 46, 18);
  FBrightnessValue.Anchors := [akTop, akRight];
  FBacklight := TLabel.Create(Self);
  FBacklight.ShowsMnemonic := False;
  FBacklight.SetBounds(ControlLeft, BrightnessTop + 34, PageWidth - ControlLeft - PageMargin, 18);
  FBacklight.Anchors := StretchAcross;
  FBacklight.WordWrap := True;
  FAutomatic := TCheckBox.Create(Self);
  FAutomatic.Text := '&Adjust brightness to the light';
  FAutomatic.SetBounds(ControlLeft, BrightnessTop + 58, 240, 18);
  FAutomatic.OnChange := @AutomaticChanged;
  FAmbient := TLabel.Create(Self);
  FAmbient.ShowsMnemonic := False;
  FAmbient.SetBounds(ControlLeft, BrightnessTop + 80, PageWidth - ControlLeft - PageMargin, 18);
  FAmbient.Anchors := StretchAcross;
  FRotationLock := TCheckBox.Create(Self);
  FRotationLock.Text := '&Lock rotation';
  FRotationLock.SetBounds(ControlLeft, BrightnessTop + 108, 240, 18);
  FRotationLock.OnChange := @RotationLockChanged;
  FRotation := TLabel.Create(Self);
  FRotation.ShowsMnemonic := False;
  FRotation.SetBounds(ControlLeft, BrightnessTop + 130, PageWidth - ControlLeft - PageMargin, 18);
  FRotation.Anchors := StretchAcross;
  FRotation.WordWrap := True;
end;

function RotationText(Rotation: LongWord): string;
begin
  case Rotation of
    DisplayRotationLeftUp: Result := 'turned with its left side up';
    DisplayRotationRightUp: Result := 'turned with its right side up';
    DisplayRotationBottomUp: Result := 'upside down';
  else
    Result := 'as built';
  end;
end;

procedure TDisplayPage.LoadRotation;
var
  Information: TDisplayInformation;
begin
  FRotationLock.OnChange := nil;
  if not DescribeDisplay(0, Information) or not Information.CanRotate then
  begin
    FRotationLock.Enabled := False;
    FRotationLock.Checked := False;
    FRotation.Text := 'No accelerometer: the screen does not turn by itself.';
  end
  else
  begin
    FRotationLock.Enabled := True;
    FRotationLock.Checked := Information.RotationLocked;
    FRotation.Text := Format('Display 1 turns with the device as a tablet; now %s.',
      [RotationText(Information.Rotation)]);
  end;
  FRotationLock.OnChange := @RotationLockChanged;
end;

procedure TDisplayPage.RotationLockChanged(Sender: TControl);
var
  Information: TDisplayInformation;
begin
  if SetRotationLock(FRotationLock.Checked, Information, True) then
    Say('kept rotation lock ' + BoolToStr(Information.RotationLocked, 'on', 'off'));
end;

procedure TDisplayPage.LoadBrightness;
var
  State: TAbiPlatformState;
  Present: Boolean;
begin
  Present := (GetPlatformState(State) = ErrorNone) and ((State.Flags and PlatformHasBacklight) <> 0);
  FBrightness.Enabled := Present;
  if not Present then
  begin
    FBrightnessValue.Text := '';
    FBacklight.Text := 'This display''s brightness is not adjustable here.';
    Exit;
  end;
  { Not moved by the update itself (OnChange would set it again). }
  FBrightness.OnChange := nil;
  FBrightness.Position := BacklightPercentOfLevel(State.BacklightLevel);
  FBrightness.OnChange := @BrightnessMoved;
  FBrightnessValue.Text := IntToStr(FBrightness.Position) + '%';
  FBacklight.Text := Format('Set through %s (%d steps). The brightness keys move it too.',
    [StrPas(@State.BacklightName[0]), State.BacklightSteps]);
  FAutomatic.Enabled := (State.Flags and PlatformHasAmbientLight) <> 0;
  FAutomatic.OnChange := nil;
  FAutomatic.Checked := (State.Flags and PlatformAutoBrightness) <> 0;
  FAutomatic.OnChange := @AutomaticChanged;
  if not FAutomatic.Enabled then
    FAmbient.Text := 'No ambient light sensor.'
  else if State.AmbientAgeMilliseconds = High(LongWord) then
    FAmbient.Text := Format('Light sensor %s: no reading yet.', [StrPas(@State.AmbientLightName[0])])
  else
    FAmbient.Text := Format('Light sensor %s: %s now.', [StrPas(@State.AmbientLightName[0]),
      AmbientLightText(State.AmbientMilliLux)]);
end;

procedure TDisplayPage.AutomaticChanged(Sender: TControl);
var
  Request: TSystemSettingsRequest;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetAutoBrightness);
  Request.PlatformValue := Ord(FAutomatic.Checked);
  if SendAsAnyone(Request) = ErrorNone then
    Say('kept auto-brightness ' + BoolToStr(FAutomatic.Checked, 'on', 'off'));
end;

procedure TDisplayPage.Tick;
begin
  { The light and the level it sets move: shown as they go, unless the
    slider is being moved. }
  if not FBrightness.Focused then
    LoadBrightness;
end;

procedure TDisplayPage.BrightnessMoved(Sender: TControl);
begin
  { Never all the way to black from here: 1% is the least. }
  if FBrightness.Position < 1 then
    FBrightness.Position := 1;
  FBrightnessValue.Text := IntToStr(FBrightness.Position) + '%';
  SetBacklightLevel(BacklightLevelOfPercent(FBrightness.Position));
end;

procedure TDisplayPage.BrightnessReleased(Sender: TControl);
var
  Request: TSystemSettingsRequest;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetBrightness);
  Request.PlatformValue := BacklightLevelOfPercent(FBrightness.Position);
  if SendAsAnyone(Request) = ErrorNone then
    Say(Format('kept brightness %d', [FBrightness.Position]));
end;

function TDisplayPage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := 'Display';
end;

function TDisplayPage.PageName: string;
begin
  Result := 'display';
end;

function TDisplayPage.DisplayNumber: LongInt;
begin
  Result := FDisplays.ItemIndex;
  if Result < 0 then
    Result := 0;
end;

function ScaleIndexOf(Percent: LongInt): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to ScaleCount - 1 do
    if ScalePercents[Index] <= Percent then
      Result := Index;
end;

procedure TDisplayPage.LoadDisplay;
var
  Information: TDisplayInformation;
  Index: LongInt;
  Width: LongInt;
  Height: LongInt;
  Current: Boolean;
begin
  FModeList := nil;
  FModes.Items.Clear;
  FLoadedMode := -1;
  Index := 0;
  while DescribeDisplayMode(DisplayNumber, Index, Width, Height, Current) do
  begin
    SetLength(FModeList, Index + 1);
    FModeList[Index].Width := Width;
    FModeList[Index].Height := Height;
    FModes.Items.Add(Format('%d x %d', [Width, Height]));
    if Current then
      FLoadedMode := Index;
    Inc(Index);
  end;
  FModes.ItemIndex := FLoadedMode;
  if DescribeDisplay(DisplayNumber, Information) then
  begin
    FLoadedScale := ScaleIndexOf(Information.ScalePercent);
    FDetails.Text := Format('%d x %d pixels, %d DPI at %d%%', [Information.Width, Information.Height,
      Information.Dpi, Information.ScalePercent]);
  end
  else
    FLoadedScale := 0;
  FScales.ItemIndex := FLoadedScale;
end;

procedure TDisplayPage.DisplayChosen(Sender: TControl);
begin
  LoadDisplay;
end;

procedure TDisplayPage.LoadSettings;
var
  Count: LongInt;
  Number: LongInt;
  Information: TDisplayInformation;
  Chosen: LongInt;
begin
  Chosen := DisplayNumber;
  FDisplays.Items.Clear;
  Count := CountDisplays;
  for Number := 0 to Count - 1 do
    if DescribeDisplay(Number, Information) then
      FDisplays.Items.Add(Format('Display %d (%d x %d)', [Number + 1, Information.Width, Information.Height]));
  if Chosen >= FDisplays.Items.Count then
    Chosen := 0;
  FDisplays.ItemIndex := Chosen;
  LoadDisplay;
  LoadBrightness;
  LoadRotation;
end;

procedure TDisplayPage.SetDisplay(ModeIndex, ScaleIndex: LongInt; Remember: Boolean);
var
  Information: TDisplayInformation;
begin
  if (ModeIndex >= 0) and (ModeIndex <= High(FModeList)) then
    SetDisplayMode(DisplayNumber, FModeList[ModeIndex].Width, FModeList[ModeIndex].Height, Information, Remember);
  SetDisplayScale(DisplayNumber, ScalePercents[ScaleIndex], Information, Remember);
end;

function TDisplayPage.Apply: Boolean;
var
  NewMode: LongInt;
  NewScale: LongInt;
  ModeChanged: Boolean;
  Information: TDisplayInformation;
begin
  Result := True;
  NewMode := FModes.ItemIndex;
  NewScale := FScales.ItemIndex;
  if NewScale < 0 then
    NewScale := FLoadedScale;
  ModeChanged := (NewMode >= 0) and (NewMode <> FLoadedMode);
  if not ModeChanged and (NewScale = FLoadedScale) then
  begin
    inherited Apply;
    Exit;
  end;
  if ModeChanged then
    SetDisplay(NewMode, NewScale, False)
  else
    SetDisplayScale(DisplayNumber, ScalePercents[NewScale], Information, False);
  Say(Format('applied display %d mode %s scale %d', [DisplayNumber, FModes.Text, ScalePercents[NewScale]]));
  if AskToKeepSettings(Window) then
  begin
    { Asked again, kept by the server this time. }
    if ModeChanged then
      SetDisplay(NewMode, NewScale, True)
    else
      SetDisplayScale(DisplayNumber, ScalePercents[NewScale], Information, True);
    Say('kept');
  end
  else
  begin
    SetDisplay(FLoadedMode, FLoadedScale, False);
    Say('reverted');
  end;
  Load;
end;

procedure TDisplayPage.TellPlaces;
begin
  SayControlPlace('display-modes', Window, FModes);
  SayControlPlace('display-scales', Window, FScales);
  SayControlPlace('display-brightness', Window, FBrightness);
  SayControlPlace('display-auto-brightness', Window, FAutomatic);
  Say('display-ambient ' + FAmbient.Text);
  SayControlPlace('display-rotation-lock', Window, FRotationLock);
  Say('display-rotation ' + FRotation.Text);
end;

end.
