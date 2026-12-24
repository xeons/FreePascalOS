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
  The Sound page's equalizer: for the output chosen at the top of the
  page and one of its routes (an HD Audio codec's speakers, headphones
  and line out, where it plays now marked), an on switch, a preset (the
  built-in ones and the user's own), the graph with a handle per band
  (ControlPanel.EqualizerGraph), the chosen band's kind, adding and
  removing bands, the preamp, the limiter, saving what is shown as a
  preset of one's own and going back to the route's default.

  What is changed plays at once (the kernel is given it directly, as
  anyone may); Apply keeps it through the system settings service
  (SystemRequestSetEqualizer). Changes not applied are taken back when
  the Control Panel closes (the kernel's equalizer as it was before).
}
unit ControlPanel.SoundEqualizer;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.ComboBox,
  Controls.Toggles,
  Controls.Slider,
  Controls.Buttons,
  Controls.EditBox,
  Audio.EqualizerDesign,
  ControlPanel.EqualizerGraph;

type
  TRouteEqualizer = record
    Loaded: Boolean;
    Settings: TEqualizerSettings;
    { The preset's name ('' made by hand). }
    Preset: string;
    KeptText: string;
    KeptPreset: string;
    { Given to the kernel to hear, not kept yet: what it had before. }
    Previewed: Boolean;
    Before: TAbiAudioEqualizer;
  end;

  TOutputEqualizers = record
    Identity: string;
    HardwareId: QWord;
    Current: LongWord;
    Routes: array[0..AudioRouteCount - 1] of TRouteEqualizer;
  end;

  TSoundEqualizer = class
  private
    FWindow: TControlWindow;
    FOnModified: TControlEvent;
    FEnabled: TCheckBox;
    FRoutes: TComboBox;
    FPresets: TComboBox;
    FReset: TButton;
    FGraph: TEqualizerGraph;
    FBandKind: TComboBox;
    FBandText: TLabel;
    FAddBand: TButton;
    FRemoveBand: TButton;
    FPreamp: TSlider;
    FPreampValue: TLabel;
    FLimiter: TCheckBox;
    FPresetName: TEditBox;
    FSavePreset: TButton;
    FOutputs: array of TOutputEqualizers;
    FRouteList: array of LongWord;
    FOutput: Integer;
    FRoute: LongWord;
    FShowing: Boolean;
    function RouteState: Pointer;
    procedure LoadRoute(Output: Integer; Route: LongWord);
    procedure ShowRoute;
    procedure ShowBand;
    procedure FillPresets;
    procedure Edited(const Settings: TEqualizerSettings; const Preset: string);
    procedure Preview;
    procedure EnabledChanged(Sender: TControl);
    procedure RouteChosen(Sender: TControl);
    procedure PresetChosen(Sender: TControl);
    procedure ResetClicked(Sender: TControl);
    procedure GraphChanged(Sender: TControl);
    procedure BandChosen(Sender: TControl);
    procedure BandKindChosen(Sender: TControl);
    procedure AddBandClicked(Sender: TControl);
    procedure RemoveBandClicked(Sender: TControl);
    procedure PreampChanged(Sender: TControl);
    procedure LimiterChanged(Sender: TControl);
    procedure SavePresetClicked(Sender: TControl);
  public
    { Its controls on Page from Top down (logical units); returns where
      they end. }
    constructor Create(Page: TControl; AWindow: TControlWindow; Top: LongInt; out Bottom: LongInt);
    { Takes back what was heard and not kept. }
    procedure Forget;
    { Forgets what it knew of the outputs (Count of them now). }
    procedure Reset(Count: Integer);
    { Shows output Number's equalizer (on the route it plays on now). }
    procedure ShowOutput(Number: Integer);
    function Modified: Boolean;
    { Keeps every change; False (after saying why) if one could not be. }
    function Apply: Boolean;
    procedure TellPlaces;
    property Graph: TEqualizerGraph read FGraph;
    property OnModified: TControlEvent read FOnModified write FOnModified;
  end;

implementation

uses
  Drawing.Rectangles,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.EqualizerPresets,
  Sys.SystemSettings,
  Audio.Outputs,
  Audio.EqualizerPresets,
  Audio.OutputEqualizers,
  Windowing.Connection,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  ControlPanel.Pages,
  ControlPanel.Report;

type
  PRouteEqualizer = ^TRouteEqualizer;

const
  ControlLeft = PageMargin + LabelWidth;
  GraphHeight = 170;
  CustomPresetText = 'Custom';
  KindOrder: array[0..4] of TEqualizerBandKind = (BandPeaking, BandLowShelf, BandHighShelf, BandLowPass,
    BandHighPass);

function MakeLabel(Page: TControl; const Text: string; Top: LongInt): TLabel;
begin
  Result := TLabel.Create(Page);
  Result.Text := Text;
  Result.SetBounds(PageMargin, Top + 2, LabelWidth - 6, 18);
end;

function MakeButton(Page: TControl; const Text: string; Left, Top, Width: LongInt; Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(Page);
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, 24);
  Result.OnClick := Handler;
end;

constructor TSoundEqualizer.Create(Page: TControl; AWindow: TControlWindow; Top: LongInt; out Bottom: LongInt);
var
  Kind: TEqualizerBandKind;
  Y: LongInt;
begin
  inherited Create;
  FWindow := AWindow;
  FOutput := -1;
  Y := Top;
  MakeLabel(Page, 'Equalizer:', Y);
  FEnabled := TCheckBox.Create(Page);
  FEnabled.Text := '&Equalizer on';
  FEnabled.SetBounds(ControlLeft, Y, 140, 20);
  FEnabled.OnChange := @EnabledChanged;
  Inc(Y, 30);
  MakeLabel(Page, 'Plays &on:', Y);
  FRoutes := TComboBox.Create(Page);
  FRoutes.SetBounds(ControlLeft, Y, PageWidth - ControlLeft - PageMargin, 22);
  FRoutes.Anchors := StretchAcross;
  FRoutes.OnChange := @RouteChosen;
  Inc(Y, 32);
  MakeLabel(Page, '&Preset:', Y);
  FPresets := TComboBox.Create(Page);
  FPresets.SetBounds(ControlLeft, Y, PageWidth - ControlLeft - PageMargin - 86, 22);
  FPresets.Anchors := StretchAcross;
  FPresets.DropDownCount := 12;
  FPresets.OnChange := @PresetChosen;
  FReset := MakeButton(Page, '&Default', PageWidth - PageMargin - 78, Y - 1, 78, @ResetClicked);
  FReset.Anchors := KeepTopRight;
  Inc(Y, 34);
  FGraph := TEqualizerGraph.Create(Page);
  FGraph.SetBounds(PageMargin, Y, PageWidth - 2 * PageMargin, GraphHeight);
  FGraph.Anchors := StretchAcross;
  FGraph.OnChange := @GraphChanged;
  FGraph.OnChosen := @BandChosen;
  Inc(Y, GraphHeight + 8);
  MakeLabel(Page, '&Band:', Y);
  FBandKind := TComboBox.Create(Page);
  FBandKind.SetBounds(ControlLeft, Y, 120, 22);
  for Kind in KindOrder do
    FBandKind.Items.Add(BandKindName(Kind));
  FBandKind.OnChange := @BandKindChosen;
  FAddBand := MakeButton(Page, '&Add', PageWidth - PageMargin - 164, Y - 1, 78, @AddBandClicked);
  FAddBand.Anchors := KeepTopRight;
  FRemoveBand := MakeButton(Page, 'Remo&ve', PageWidth - PageMargin - 78, Y - 1, 78, @RemoveBandClicked);
  FRemoveBand.Anchors := KeepTopRight;
  Inc(Y, 26);
  FBandText := TLabel.Create(Page);
  FBandText.ShowsMnemonic := False;
  FBandText.SetBounds(ControlLeft, Y, PageWidth - ControlLeft - PageMargin, 18);
  FBandText.Anchors := StretchAcross;
  Inc(Y, 26);
  MakeLabel(Page, 'P&reamp:', Y + 4);
  FPreamp := TSlider.Create(Page);
  FPreamp.SetBounds(ControlLeft, Y, 180, 30);
  { Half decibels. }
  FPreamp.SetRange(Round(MinimumPreamp * 2), Round(MaximumPreamp * 2));
  FPreamp.TickStep := 12;
  FPreamp.PageStep := 6;
  FPreamp.OnChange := @PreampChanged;
  FPreampValue := TLabel.Create(Page);
  FPreampValue.ShowsMnemonic := False;
  FPreampValue.SetBounds(ControlLeft + 186, Y + 6, 60, 18);
  FLimiter := TCheckBox.Create(Page);
  FLimiter.Text := '&Limiter';
  FLimiter.SetBounds(PageWidth - PageMargin - 80, Y + 5, 80, 20);
  FLimiter.Anchors := KeepTopRight;
  FLimiter.OnChange := @LimiterChanged;
  Inc(Y, 38);
  MakeLabel(Page, 'Sa&ve as:', Y);
  FPresetName := TEditBox.Create(Page);
  FPresetName.SetBounds(ControlLeft, Y, PageWidth - ControlLeft - PageMargin - 86, 22);
  FPresetName.Anchors := StretchAcross;
  FPresetName.Placeholder := 'a name for your preset';
  FSavePreset := MakeButton(Page, '&Save', PageWidth - PageMargin - 78, Y - 1, 78, @SavePresetClicked);
  FSavePreset.Anchors := KeepTopRight;
  Bottom := Y + 30;
end;

function TSoundEqualizer.RouteState: Pointer;
begin
  Result := @FOutputs[FOutput].Routes[FRoute];
end;

procedure TSoundEqualizer.Reset(Count: Integer);
begin
  Forget;
  FOutputs := nil;
  SetLength(FOutputs, Count);
  FOutput := -1;
end;

procedure TSoundEqualizer.LoadRoute(Output: Integer; Route: LongWord);
var
  State: PRouteEqualizer;
  Store: TSettings;
  Section, Text: string;
begin
  State := @FOutputs[Output].Routes[Route];
  if State^.Loaded then
    Exit;
  Section := EqualizerSettingSection(FOutputs[Output].Identity, Route);
  Store := OpenSystemSettings;
  Text := Store.ReadString(Section + '/Text', '');
  State^.Preset := Store.ReadString(Section + '/Preset', '');
  Store.Free;
  if (Text = '') or not ParseEqualizerText(Text, State^.Settings) then
  begin
    State^.Preset := DefaultPresetName(FOutputs[Output].HardwareId, Route);
    FindBuiltInPreset(State^.Preset, State^.Settings);
  end;
  State^.KeptText := EqualizerText(State^.Settings);
  State^.KeptPreset := State^.Preset;
  State^.Loaded := True;
end;

procedure TSoundEqualizer.ShowOutput(Number: Integer);
var
  Route: LongWord;
  Name: string;
begin
  if (Number < 0) or (Number > High(FOutputs)) then
    Exit;
  FOutput := Number;
  if FOutputs[Number].Identity = '' then
  begin
    FOutputs[Number].Identity := OutputEqualizerIdentity(Number);
    FOutputs[Number].HardwareId := AudioOutputHardwareId(Number);
  end;
  FOutputs[Number].Current := AudioOutputRoute(Number);
  FRouteList := nil;
  FShowing := True;
  FRoutes.Items.Clear;
  if Copy(FOutputs[Number].Identity, 1, 7) = 'hdaudio' then
    FRouteList := [AudioRouteSpeaker, AudioRouteHeadphones, AudioRouteLineOut]
  else
    FRouteList := [AudioRouteMain];
  FRoute := FRouteList[0];
  for Route in FRouteList do
  begin
    Name := RouteName(Route);
    if Route = FOutputs[Number].Current then
    begin
      Name := Name + ' (playing now)';
      FRoute := Route;
    end;
    FRoutes.Items.Add(Name);
  end;
  for Route := 0 to High(FRouteList) do
    if FRouteList[Route] = FRoute then
      FRoutes.ItemIndex := Route;
  FShowing := False;
  ShowRoute;
end;

procedure TSoundEqualizer.FillPresets;
var
  Index: Integer;
  Preset: TUserEqualizerPreset;
  State: PRouteEqualizer;
  Chosen: Integer;
begin
  State := RouteState;
  FPresets.Items.Clear;
  Chosen := -1;
  for Index := 0 to BuiltInPresetCount - 1 do
  begin
    FPresets.Items.Add(BuiltInPresetName(Index));
    if BuiltInPresetName(Index) = State^.Preset then
      Chosen := Index;
  end;
  for Preset in LoadUserEqualizerPresets do
  begin
    FPresets.Items.Add(Preset.Name);
    if Preset.Name = State^.Preset then
      Chosen := FPresets.Items.Count - 1;
  end;
  if Chosen < 0 then
  begin
    FPresets.Items.Add(CustomPresetText);
    Chosen := FPresets.Items.Count - 1;
  end;
  FPresets.ItemIndex := Chosen;
end;

procedure TSoundEqualizer.ShowRoute;
var
  State: PRouteEqualizer;
begin
  if FOutput < 0 then
    Exit;
  LoadRoute(FOutput, FRoute);
  State := RouteState;
  FShowing := True;
  FEnabled.Checked := State^.Settings.Enabled;
  FillPresets;
  FGraph.Settings := State^.Settings;
  FPreamp.Position := Round(State^.Settings.Preamp * 2);
  FLimiter.Checked := State^.Settings.Limiter;
  FShowing := False;
  FPreampValue.Text := NumberText(State^.Settings.Preamp, 1) + ' dB';
  ShowBand;
end;

procedure TSoundEqualizer.ShowBand;
var
  Index: Integer;
  Settings: TEqualizerSettings;
begin
  Settings := FGraph.Settings;
  FShowing := True;
  if FGraph.Chosen >= 0 then
  begin
    for Index := 0 to High(KindOrder) do
      if KindOrder[Index] = Settings.Bands[FGraph.Chosen].Kind then
        FBandKind.ItemIndex := Index;
    FBandText.Text := BandText(Settings.Bands[FGraph.Chosen]);
  end
  else
  begin
    FBandKind.ItemIndex := -1;
    if Settings.BandCount = 0 then
      FBandText.Text := 'No bands: Add makes one, or double-click the graph.'
    else
      FBandText.Text := 'Click a band''s handle to change it; drag it, the wheel for its width.';
  end;
  FShowing := False;
  FBandKind.Enabled := FGraph.Chosen >= 0;
  FRemoveBand.Enabled := FGraph.Chosen >= 0;
  FAddBand.Enabled := Settings.BandCount < AudioEqualizerMaximumBands;
end;

procedure TSoundEqualizer.Preview;
var
  State: PRouteEqualizer;
begin
  State := RouteState;
  if not State^.Previewed then
  begin
    FillChar(State^.Before, SizeOf(State^.Before), 0);
    State^.Before.Route := FRoute;
    if GetAudioOutputEqualizer(FOutput, State^.Before) = ErrorNone then
      State^.Previewed := True;
  end;
  ApplyOutputEqualizer(FOutput, FRoute, State^.Settings);
end;

procedure TSoundEqualizer.Edited(const Settings: TEqualizerSettings; const Preset: string);
var
  State: PRouteEqualizer;
begin
  if FShowing or (FOutput < 0) then
    Exit;
  State := RouteState;
  State^.Settings := Settings;
  State^.Preset := Preset;
  Preview;
  ShowRoute;
  Say('equalizer ' + EqualizerText(Settings));
  if Assigned(FOnModified) then
    FOnModified(FGraph);
end;

procedure TSoundEqualizer.EnabledChanged(Sender: TControl);
var
  Settings: TEqualizerSettings;
begin
  if FShowing or (FOutput < 0) then
    Exit;
  Settings := FGraph.Settings;
  Settings.Enabled := FEnabled.Checked;
  Edited(Settings, PRouteEqualizer(RouteState)^.Preset);
end;

procedure TSoundEqualizer.RouteChosen(Sender: TControl);
begin
  if FShowing or (FRoutes.ItemIndex < 0) then
    Exit;
  FRoute := FRouteList[FRoutes.ItemIndex];
  ShowRoute;
end;

procedure TSoundEqualizer.PresetChosen(Sender: TControl);
var
  Name, Text: string;
  Settings: TEqualizerSettings;
begin
  if FShowing or (FPresets.ItemIndex < 0) then
    Exit;
  Name := FPresets.Items[FPresets.ItemIndex];
  if Name = CustomPresetText then
    Exit;
  if not FindBuiltInPreset(Name, Settings) then
    if not (FindUserEqualizerPresetText(Name, Text) and ParseEqualizerText(Text, Settings)) then
      Exit;
  Edited(Settings, Name);
end;

procedure TSoundEqualizer.ResetClicked(Sender: TControl);
var
  Name: string;
  Settings: TEqualizerSettings;
begin
  if FOutput < 0 then
    Exit;
  Name := DefaultPresetName(FOutputs[FOutput].HardwareId, FRoute);
  FindBuiltInPreset(Name, Settings);
  Edited(Settings, Name);
end;

procedure TSoundEqualizer.GraphChanged(Sender: TControl);
var
  Settings: TEqualizerSettings;
begin
  Settings := FGraph.Settings;
  { Bands moved: an equalizer of one's own, and on. }
  Settings.Enabled := True;
  Edited(Settings, '');
end;

procedure TSoundEqualizer.BandChosen(Sender: TControl);
begin
  ShowBand;
end;

procedure TSoundEqualizer.BandKindChosen(Sender: TControl);
var
  Settings: TEqualizerSettings;
  Chosen: Integer;
begin
  Chosen := FGraph.Chosen;
  if FShowing or (Chosen < 0) or (FBandKind.ItemIndex < 0) then
    Exit;
  Settings := FGraph.Settings;
  Settings.Bands[Chosen].Kind := KindOrder[FBandKind.ItemIndex];
  if not BandHasGain(Settings.Bands[Chosen].Kind) then
    Settings.Bands[Chosen].Gain := 0;
  Settings.Enabled := True;
  Edited(Settings, '');
end;

procedure TSoundEqualizer.AddBandClicked(Sender: TControl);
var
  Settings: TEqualizerSettings;
begin
  Settings := FGraph.Settings;
  if not AddBand(Settings, MakeBand(BandPeaking, 1000, 0, 1)) then
    Exit;
  Settings.Enabled := True;
  Edited(Settings, '');
end;

procedure TSoundEqualizer.RemoveBandClicked(Sender: TControl);
begin
  FGraph.RemoveChosen;
end;

procedure TSoundEqualizer.PreampChanged(Sender: TControl);
var
  Settings: TEqualizerSettings;
begin
  FPreampValue.Text := NumberText(FPreamp.Position / 2, 1) + ' dB';
  if FShowing then
    Exit;
  Settings := FGraph.Settings;
  Settings.Preamp := FPreamp.Position / 2;
  Settings.Enabled := True;
  Edited(Settings, '');
end;

procedure TSoundEqualizer.LimiterChanged(Sender: TControl);
var
  Settings: TEqualizerSettings;
begin
  if FShowing then
    Exit;
  Settings := FGraph.Settings;
  Settings.Limiter := FLimiter.Checked;
  Edited(Settings, '');
end;

procedure TSoundEqualizer.SavePresetClicked(Sender: TControl);
var
  Name: string;
  Settings: TEqualizerSettings;
begin
  Name := Trim(FPresetName.Text);
  if (FOutput < 0) or (Name = '') then
    Exit;
  if FindBuiltInPreset(Name, Settings) then
  begin
    ShowMessageBox('Sound', 'A built-in preset is called that: choose another name.', MessageOk, SignWarning,
      FWindow);
    Exit;
  end;
  Settings := FGraph.Settings;
  SaveUserEqualizerPreset(Name, EqualizerText(Settings));
  FPresetName.Text := '';
  Say('equalizer preset saved ' + Name);
  Edited(Settings, Name);
end;

function TSoundEqualizer.Modified: Boolean;
var
  Output: Integer;
  Route: LongWord;
begin
  Result := False;
  for Output := 0 to High(FOutputs) do
    for Route := 0 to AudioRouteCount - 1 do
      with FOutputs[Output].Routes[Route] do
        if Loaded and ((EqualizerText(Settings) <> KeptText) or (Preset <> KeptPreset)) then
          Exit(True);
end;

procedure TSoundEqualizer.Forget;
var
  Output: Integer;
  Route: LongWord;
begin
  for Output := 0 to High(FOutputs) do
    for Route := 0 to AudioRouteCount - 1 do
      if FOutputs[Output].Routes[Route].Previewed then
      begin
        SetAudioOutputEqualizer(Output, FOutputs[Output].Routes[Route].Before);
        FOutputs[Output].Routes[Route].Previewed := False;
      end;
end;

function TSoundEqualizer.Apply: Boolean;
var
  Output: Integer;
  Route: LongWord;
  State: PRouteEqualizer;
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Result := True;
  for Output := 0 to High(FOutputs) do
    for Route := 0 to AudioRouteCount - 1 do
    begin
      State := @FOutputs[Output].Routes[Route];
      if not State^.Loaded or ((EqualizerText(State^.Settings) = State^.KeptText) and
         (State^.Preset = State^.KeptPreset)) then
        Continue;
      Request := NewSystemSettingsRequest(SystemRequestSetEqualizer);
      Request.Output := LongWord(Output);
      Request.PlatformValue := Route;
      SetRequestText(Request.Text, EqualizerText(State^.Settings));
      SetRequestText(Request.FullName, State^.Preset);
      Error := SendAsAnyone(Request);
      if Error <> ErrorNone then
        { No service: this boot only. }
        Error := ApplyOutputEqualizer(Output, Route, State^.Settings);
      if Error <> ErrorNone then
      begin
        ShowMessageBox('Sound', 'The equalizer could not be set. ' + RefusalText(Error), MessageOk, SignError,
          FWindow);
        Result := False;
        Continue;
      end;
      State^.KeptText := EqualizerText(State^.Settings);
      State^.KeptPreset := State^.Preset;
      State^.Previewed := False;
      Say(Format('applied equalizer %d %s %s', [Output, RouteKey(Route), State^.KeptText]));
    end;
end;

procedure TSoundEqualizer.TellPlaces;
var
  Index: Integer;
  Point: TPoint;
begin
  SayControlPlace('equalizer-on', FWindow, FEnabled);
  SayControlPlace('equalizer-route', FWindow, FRoutes);
  SayControlPlace('equalizer-preset', FWindow, FPresets);
  SayControlPlace('equalizer-default', FWindow, FReset);
  SayControlPlace('equalizer-graph', FWindow, FGraph);
  SayControlPlace('equalizer-add', FWindow, FAddBand);
  SayControlPlace('equalizer-limiter', FWindow, FLimiter);
  for Index := 0 to FGraph.Settings.BandCount - 1 do
  begin
    Point := FGraph.HandlePoint(Index);
    SayPlace('equalizer-band-' + IntToStr(Index), FWindow, FGraph, Point.X, Point.Y);
  end;
  Point := FGraph.PointOf(1000, 9);
  SayPlace('equalizer-1k-plus9', FWindow, FGraph, Point.X, Point.Y);
end;

end.
