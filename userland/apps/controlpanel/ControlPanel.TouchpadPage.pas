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
  The Touchpad page: every setting of Windowing.TouchpadOptions, on four
  tabs - General (on, off with a mouse, speed and acceleration, palms
  and typing), Taps and clicks, Scrolling and zoom, Swipes - and what
  the display server knows (touchpads found, mice connected). Applying
  gives them to the display server and keeps them in the user's
  settings (Windowing.TouchpadSettings), as the Mouse page does.

  The controls are made from a table (a check box for each on-or-off
  setting, a slider with a number box for each range, a list for the
  swipes), so a setting added to the options needs a line here only.
}
unit ControlPanel.TouchpadPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Windowing.TouchpadOptions,
  Windowing.TouchpadSettings,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Toggles,
  Controls.Slider,
  Controls.NumericUpDown,
  Controls.ComboBox,
  Controls.TabControl,
  ControlPanel.Pages;

type
  TTouchpadPage = class(TSettingsPage)
  private
    FTabs: TTabControl;
    FStatus: TLabel;
    FChecks: array[TTouchpadSetting] of TCheckBox;
    FSliders: array[TTouchpadSetting] of TSlider;
    FValues: array[TTouchpadSetting] of TNumericUpDown;
    FChoices: array[TTouchpadSetting] of TComboBox;
    procedure MakeControl(Tab: TControl; Setting: TTouchpadSetting; var Top: LongInt);
    procedure SliderChanged(Sender: TControl);
    procedure ValueBoxChanged(Sender: TControl);
    procedure ShowSettings(const Settings: TTouchpadSettings);
    function ShownSettings: TTouchpadSettings;
    procedure ShowState(const State: TTouchpadState);
  protected
    procedure LoadSettings; override;
    procedure ReloadSettings(const Group: string); override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    function SettingsGroups: TStringArray; override;
    function Apply: Boolean; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  Controls.MessageBoxes,
  ControlPanel.Report;

type
  TTab = (TabGeneral, TabTaps, TabScrolling, TabSwipes);

  TSettingRow = record
    Tab: TTab;
    Caption: string;
  end;

const
  OnOff: array[Boolean] of string = ('off', 'on');
  TabCaptions: array[TTab] of string = ('&General', '&Taps and clicks', 'Scrolling and &zoom', 'S&wipes');
  TabMargin = 8;
  RowStep = 26;
  SliderCaptionWidth = 150;
  SliderWidth = 170;
  ValueWidth = 56;
  ChoiceWidth = 200;
  StatusHeight = 18;

  Rows: array[TTouchpadSetting] of TSettingRow = (
    (Tab: TabGeneral; Caption: 'Use the &touchpad'),
    (Tab: TabGeneral; Caption: 'Turn it off while a &mouse is connected'),
    (Tab: TabGeneral; Caption: 'Pointer &speed:'),
    (Tab: TabGeneral; Caption: '&Acceleration:'),
    (Tab: TabTaps; Caption: '&Tap to click (two fingers: right, three: middle)'),
    (Tab: TabTaps; Caption: 'Tap and &drag (tap, then touch again and move)'),
    (Tab: TabTaps; Caption: 'Drag &lock (the drag survives lifting briefly)'),
    (Tab: TabTaps; Caption: 'Press with two fingers to &right-click, three to middle-click'),
    (Tab: TabTaps; Caption: 'Press the bottom right &corner to right-click'),
    (Tab: TabScrolling; Caption: 'Scroll with &two fingers'),
    (Tab: TabScrolling; Caption: 'Scroll along the &edges (right: up and down, bottom: sideways)'),
    (Tab: TabScrolling; Caption: '&Natural scrolling (the content follows the fingers)'),
    (Tab: TabScrolling; Caption: 'Scroll &sideways too'),
    (Tab: TabScrolling; Caption: '&Keep scrolling after a flick'),
    (Tab: TabScrolling; Caption: 'Scrolling s&peed:'),
    (Tab: TabScrolling; Caption: '&Pinch to zoom'),
    (Tab: TabSwipes; Caption: '&Three fingers:'),
    (Tab: TabSwipes; Caption: '&Four fingers:'),
    (Tab: TabGeneral; Caption: 'Ignore &palms (large touches, touches at the sides)'),
    (Tab: TabGeneral; Caption: 'Ignore touches while t&yping'),
    (Tab: TabGeneral; Caption: 'Typing &delay (ms):'));

  SwipeChoices: array[0..2] of string = ('Nothing', 'Switch windows; show desktop',
    'Switch desktops; show desktop');

function IsSwitch(Setting: TTouchpadSetting): Boolean;
begin
  Result := (TouchpadSettingInfos[Setting].Minimum = 0) and (TouchpadSettingInfos[Setting].Maximum = 1);
end;

function IsSwipe(Setting: TTouchpadSetting): Boolean;
begin
  Result := Setting in [TouchpadThreeFingerSwipes, TouchpadFourFingerSwipes];
end;

procedure TTouchpadPage.MakeControl(Tab: TControl; Setting: TTouchpadSetting; var Top: LongInt);
var
  Caption: TLabel;
  Index: LongInt;
  Info: TTouchpadSettingInfo;
begin
  Info := TouchpadSettingInfos[Setting];
  if IsSwitch(Setting) then
  begin
    FChecks[Setting] := TCheckBox.Create(Tab);
    FChecks[Setting].Text := Rows[Setting].Caption;
    FChecks[Setting].SetBounds(TabMargin, Top, Tab.DesignWidth - 2 * TabMargin, 20);
    FChecks[Setting].Anchors := StretchAcross;
    FChecks[Setting].OnChange := @ControlChanged;
    Inc(Top, RowStep);
    Exit;
  end;
  Caption := TLabel.Create(Tab);
  Caption.Text := Rows[Setting].Caption;
  Caption.SetBounds(TabMargin, Top + 4, SliderCaptionWidth - 6, 18);
  if IsSwipe(Setting) then
  begin
    FChoices[Setting] := TComboBox.Create(Tab);
    FChoices[Setting].SetBounds(TabMargin + SliderCaptionWidth, Top, ChoiceWidth, RowHeight);
    for Index := Low(SwipeChoices) to High(SwipeChoices) do
      FChoices[Setting].Items.Add(SwipeChoices[Index]);
    FChoices[Setting].OnChange := @ControlChanged;
    Inc(Top, RowStep + 4);
    Exit;
  end;
  FSliders[Setting] := TSlider.Create(Tab);
  FSliders[Setting].SetBounds(TabMargin + SliderCaptionWidth, Top - 2, SliderWidth, 30);
  FSliders[Setting].SetRange(Info.Minimum, Info.Maximum);
  if Info.Maximum - Info.Minimum > 100 then
  begin
    FSliders[Setting].TickStep := 100;
    FSliders[Setting].PageStep := 100;
  end
  else
  begin
    FSliders[Setting].TickStep := 1;
    FSliders[Setting].PageStep := 5;
  end;
  FSliders[Setting].OnChange := @SliderChanged;
  FValues[Setting] := TNumericUpDown.Create(Tab);
  FValues[Setting].SetBounds(TabMargin + SliderCaptionWidth + SliderWidth + 8, Top + 2, ValueWidth, 22);
  FValues[Setting].SetRange(Info.Minimum, Info.Maximum);
  FValues[Setting].OnValueChanged := @ValueBoxChanged;
  Inc(Top, RowStep + 12);
end;

constructor TTouchpadPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Tab: TTab;
  TabPages: array[TTab] of TControl;
  Tops: array[TTab] of LongInt;
  Setting: TTouchpadSetting;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  FStatus := TLabel.Create(Self);
  FStatus.SetBounds(PageMargin, 28, PageWidth - 2 * PageMargin, StatusHeight);
  FStatus.Anchors := StretchAcross;
  FTabs := TTabControl.Create(Self);
  FTabs.SetBounds(PageMargin, 28 + StatusHeight + 6, PageWidth - 2 * PageMargin,
    PageHeight - (28 + StatusHeight + 6) - PageMargin);
  FTabs.Anchors := StretchBoth;
  for Tab := Low(TTab) to High(TTab) do
    TabPages[Tab] := FTabs.AddPage(TabCaptions[Tab]);
  FTabs.DesignPagesForBounds;
  for Tab := Low(TTab) to High(TTab) do
    Tops[Tab] := 8;
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    MakeControl(TabPages[Rows[Setting].Tab], Setting, Tops[Rows[Setting].Tab]);
end;

function TTouchpadPage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := TouchpadSettingsGroup;
end;

function TTouchpadPage.PageName: string;
begin
  Result := 'touchpad';
end;

procedure TTouchpadPage.SliderChanged(Sender: TControl);
var
  Setting: TTouchpadSetting;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    if FSliders[Setting] = Sender then
      FValues[Setting].Value := FSliders[Setting].Position;
  MarkModified;
end;

{ A value typed or stepped moves its slider (which marks the page
  modified). }
procedure TTouchpadPage.ValueBoxChanged(Sender: TControl);
var
  Setting: TTouchpadSetting;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    if FValues[Setting] = Sender then
      FSliders[Setting].Position := FValues[Setting].IntegerValue;
end;

procedure TTouchpadPage.ShowSettings(const Settings: TTouchpadSettings);
var
  Setting: TTouchpadSetting;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    if FChecks[Setting] <> nil then
      FChecks[Setting].Checked := Settings[Setting] <> 0
    else if FChoices[Setting] <> nil then
      FChoices[Setting].ItemIndex := Settings[Setting]
    else if FSliders[Setting] <> nil then
    begin
      FSliders[Setting].Position := Settings[Setting];
      FValues[Setting].Value := Settings[Setting];
    end;
end;

function TTouchpadPage.ShownSettings: TTouchpadSettings;
var
  Setting: TTouchpadSetting;
begin
  Result := DefaultTouchpadSettings;
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    if FChecks[Setting] <> nil then
      Result[Setting] := Ord(FChecks[Setting].Checked)
    else if FChoices[Setting] <> nil then
      Result[Setting] := ClampTouchpadSetting(Setting, FChoices[Setting].ItemIndex)
    else if FSliders[Setting] <> nil then
      Result[Setting] := FSliders[Setting].Position;
end;

procedure TTouchpadPage.ShowState(const State: TTouchpadState);
var
  Summary: string;
begin
  if State.Touchpads = 0 then
    Summary := 'No touchpad has been used yet'
  else if State.Touchpads = 1 then
    Summary := 'A touchpad'
  else
    Summary := Format('%d touchpads', [State.Touchpads]);
  if State.ExternalPointers = 1 then
    Summary := Summary + '; a mouse is connected'
  else if State.ExternalPointers > 1 then
    Summary := Summary + Format('; %d mice are connected', [State.ExternalPointers]);
  FStatus.Text := Summary + '.';
end;

procedure TTouchpadPage.LoadSettings;
var
  Settings: TTouchpadSettings;
  State: TTouchpadState;
begin
  AskTouchpadSettings(Settings, State);
  ShowSettings(Settings);
  ShowState(State);
end;

{ Changed elsewhere: what the user's settings say now, which the session
  manager gives the display server (it may not have them yet). }
procedure TTouchpadPage.ReloadSettings(const Group: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  ShowSettings(RememberedTouchpadSettings(Store));
  Store.Free;
end;

function TTouchpadPage.Apply: Boolean;
var
  Applied: TTouchpadSettings;
  Store: TSettings;
begin
  Result := ChangeTouchpadSettings(ShownSettings, Applied);
  if not Result then
  begin
    ShowMessageBox('Touchpad', 'The display server did not take the touchpad settings.', MessageOk, SignError,
      Window);
    Exit;
  end;
  Store := OpenSettings;
  if Store.HasScope(ScopeUser) then
  begin
    RememberTouchpadSettings(Store, Applied);
    Store.Flush;
  end;
  Store.Free;
  Say(Format('applied touchpad %s, speed %d, acceleration %d, tap to click %s, natural scrolling %s',
    [OnOff[Applied[TouchpadOn] <> 0], Applied[TouchpadSpeed], Applied[TouchpadAcceleration],
     OnOff[Applied[TouchpadTapToClick] <> 0], OnOff[Applied[TouchpadNaturalScroll] <> 0]]));
  inherited Apply;
end;

procedure TTouchpadPage.TellPlaces;
begin
  SayControlPlace('touchpad-on', Window, FChecks[TouchpadOn]);
  SayControlPlace('touchpad-speed', Window, FSliders[TouchpadSpeed]);
end;

end.
