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
  View > Options (O): the player's settings on four pages.

    Player    keep the window's size and place, always on top, how long
              full screen waits before hiding the controls
    Playback  start playing when a file opens, go on from where a file
              was left, the jump lengths (small, normal, large), repeat
    Keys      every command and its key: pick one, press the new key in
              the box (or type its name) and Set; Clear takes it away,
              Defaults puts them all back
    Audio     the output the sound goes to, mixing down to stereo

  OK keeps the changes in the settings record (the window saves and
  applies it); Cancel forgets them.
}
unit MediaPlayer.OptionsDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  MediaPlayer.Settings,
  MediaPlayer.KeyMap;

{ True if OK was pressed: Settings and Keys hold the changes. }
function ShowOptions(Owner: TWindow; var Settings: TPlayerSettings; Keys: TKeyMap): Boolean;

implementation

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Labels,
  Controls.Buttons,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.EditBox,
  Controls.NumericUpDown,
  Controls.ListView,
  Controls.Panels,
  Controls.PreferencesWindow,
  Audio.Outputs,
  Media.Playlists,
  MediaPlayer.Commands,
  MediaPlayer.Output;

const
  PageWidth = 520;
  PageHeight = 380;
  Margin = 12;
  RowHeight = 28;

type
  { A box that takes the next key pressed as its text ("Ctrl+G"). }
  TKeyCaptureBox = class(TEditBox)
  public
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  end;

  TOptionsPages = class
  private
    FKeys: TKeyMap;
    FKeyList: TListView;
    FKeyBox: TKeyCaptureBox;
    FRememberPlace, FOnTop, FAutoPlay, FRememberPositions, FDownmix: TCheckBox;
    FHideAfter, FSmallStep, FStep, FLargeStep: TNumericUpDown;
    FRepeat, FOutput: TComboBox;
    procedure BuildPlayer(Page: TControl);
    procedure BuildPlayback(Page: TControl);
    procedure BuildKeys(Page: TControl);
    procedure BuildAudio(Page: TControl);
    procedure FillKeys;
    procedure KeyChosen(Sender: TControl);
    procedure SetClicked(Sender: TControl);
    procedure ClearClicked(Sender: TControl);
    procedure DefaultsClicked(Sender: TControl);
    procedure Load(const Settings: TPlayerSettings);
    procedure Store(var Settings: TPlayerSettings);
  end;

function TKeyCaptureBox.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Name: string;
begin
  Name := KeyName(Code, Modifiers);
  { Modifier keys alone, Tab and Backspace go on as usual. }
  if (Name = '') or (Pos('Key', Name) > 0) or (Name = 'Tab') or (Name = 'Backspace') then
    Exit(inherited KeyDown(Code, Character, Modifiers));
  Text := Name;
  Result := True;
end;

function AddLabel(Parent: TControl; const Caption: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top + 3, Width, 18);
end;

function AddCheck(Parent: TControl; const Caption: string; Top: LongInt): TCheckBox;
begin
  Result := TCheckBox.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(Margin, Top, PageWidth - 2 * Margin, 20);
end;

function AddNumber(Parent: TControl; const Caption: string; Top: LongInt; Minimum, Maximum: Double;
  const Units: string): TNumericUpDown;
begin
  AddLabel(Parent, Caption, Margin, Top, 260);
  Result := TNumericUpDown.Create(Parent);
  Result.Minimum := Minimum;
  Result.Maximum := Maximum;
  Result.Increment := 1;
  Result.SetBounds(Margin + 270, Top, 80, 22);
  AddLabel(Parent, Units, Margin + 358, Top, 120);
end;

function AddButton(Parent: TControl; const Caption: string; Left, Top, Width: LongInt; Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, 23);
  Result.OnClick := Handler;
end;

procedure TOptionsPages.BuildPlayer(Page: TControl);
begin
  FRememberPlace := AddCheck(Page, '&Remember the window''s size and place', Margin);
  FOnTop := AddCheck(Page, 'Always on &top', Margin + RowHeight);
  FHideAfter := AddNumber(Page, '&Full screen hides the controls after', Margin + 2 * RowHeight + 8, 1, 30,
    'seconds still');
end;

procedure TOptionsPages.BuildPlayback(Page: TControl);
begin
  FAutoPlay := AddCheck(Page, '&Start playing when a file is opened', Margin);
  FRememberPositions := AddCheck(Page, '&Go on from where each file was left', Margin + RowHeight);
  FSmallStep := AddNumber(Page, 'Small &jump (Shift+arrows)', Margin + 2 * RowHeight + 8, 1, 600, 'seconds');
  FStep := AddNumber(Page, '&Jump (arrows)', Margin + 3 * RowHeight + 8, 1, 600, 'seconds');
  FLargeStep := AddNumber(Page, '&Large jump (Ctrl+arrows)', Margin + 4 * RowHeight + 8, 1, 3600, 'seconds');
  AddLabel(Page, '&Repeat', Margin, Margin + 5 * RowHeight + 16, 120);
  FRepeat := TComboBox.Create(Page);
  FRepeat.Items.Add('Off');
  FRepeat.Items.Add('The whole playlist');
  FRepeat.Items.Add('The file playing');
  FRepeat.SetBounds(Margin + 270, Margin + 5 * RowHeight + 16, 180, 22);
end;

procedure TOptionsPages.BuildKeys(Page: TControl);
begin
  FKeyList := TListView.Create(Page);
  FKeyList.SetBounds(Margin, Margin, PageWidth - 2 * Margin, PageHeight - 3 * Margin - 30);
  FKeyList.Anchors := [akLeft, akTop, akRight, akBottom];
  FKeyList.AddColumn('Command', 260);
  FKeyList.AddColumn('Key', 180);
  FKeyList.SpringColumn := 0;
  FKeyList.OnChange := @KeyChosen;
  AddLabel(Page, '&Key:', Margin, PageHeight - Margin - 26, 36);
  FKeyBox := TKeyCaptureBox.Create(Page);
  FKeyBox.SetBounds(Margin + 40, PageHeight - Margin - 26, 150, 22);
  AddButton(Page, '&Set', Margin + 200, PageHeight - Margin - 26, 70, @SetClicked);
  AddButton(Page, '&Clear', Margin + 276, PageHeight - Margin - 26, 70, @ClearClicked);
  AddButton(Page, '&Defaults', Margin + 352, PageHeight - Margin - 26, 90, @DefaultsClicked);
  FillKeys;
end;

procedure TOptionsPages.BuildAudio(Page: TControl);
var
  Number: Integer;
  State: TAudioOutputState;
  Name: string;
begin
  AddLabel(Page, 'Play the sound &on', Margin, Margin, 150);
  FOutput := TComboBox.Create(Page);
  FOutput.Items.Add('The system''s default output');
  for Number := 0 to AudioOutputCount - 1 do
  begin
    Name := AudioOutputPath(Number);
    if DescribeAudioOutput(Number, State) then
      Name := AudioOutputKindName(State.Kind) + ' (' + Name + ')';
    FOutput.Items.Add(Name);
  end;
  FOutput.SetBounds(Margin + 160, Margin, 300, 22);
  FDownmix := AddCheck(Page, '&Mix surround sound down to stereo', Margin + RowHeight + 8);
end;

procedure TOptionsPages.FillKeys;
var
  Command: TPlayerCommand;
  Chosen: LongInt;
begin
  Chosen := FKeyList.ItemIndex;
  FKeyList.Clear;
  for Command := FirstCommand to LastCommand do
    FKeyList.AddRow([CommandCaption(Command), FKeys.KeyText(Command)]);
  if Chosen >= 0 then
    FKeyList.ItemIndex := Chosen;
end;

function CommandOfRow(Row: LongInt): TPlayerCommand;
begin
  Result := TPlayerCommand(Ord(FirstCommand) + Row);
end;

procedure TOptionsPages.KeyChosen(Sender: TControl);
begin
  if FKeyList.ItemIndex >= 0 then
    FKeyBox.Text := FKeys.KeyText(CommandOfRow(FKeyList.ItemIndex));
end;

procedure TOptionsPages.SetClicked(Sender: TControl);
var
  Code, Modifiers: LongWord;
begin
  if (FKeyList.ItemIndex < 0) or not ParseKeyName(FKeyBox.Text, Code, Modifiers) then
    Exit;
  FKeys.Bind(CommandOfRow(FKeyList.ItemIndex), Code, Modifiers);
  FillKeys;
end;

procedure TOptionsPages.ClearClicked(Sender: TControl);
begin
  if FKeyList.ItemIndex < 0 then
    Exit;
  FKeys.Bind(CommandOfRow(FKeyList.ItemIndex), 0, 0);
  FKeyBox.Text := '';
  FillKeys;
end;

procedure TOptionsPages.DefaultsClicked(Sender: TControl);
begin
  FKeys.ResetToDefaults;
  FillKeys;
end;

procedure TOptionsPages.Load(const Settings: TPlayerSettings);
var
  Index: Integer;
begin
  FRememberPlace.Checked := Settings.RememberPlace;
  FOnTop.Checked := Settings.OnTop;
  FHideAfter.Value := Settings.HideControlsAfter div 1000;
  FAutoPlay.Checked := Settings.AutoPlay;
  FRememberPositions.Checked := Settings.RememberPositions;
  FSmallStep.Value := Settings.SmallStep;
  FStep.Value := Settings.Step;
  FLargeStep.Value := Settings.LargeStep;
  FRepeat.ItemIndex := Ord(Settings.RepeatMode);
  FDownmix.Checked := Settings.Downmix;
  FOutput.ItemIndex := 0;
  for Index := 0 to AudioOutputCount - 1 do
    if AudioOutputPath(Index) = Settings.AudioOutput then
      FOutput.ItemIndex := Index + 1;
end;

procedure TOptionsPages.Store(var Settings: TPlayerSettings);
begin
  Settings.RememberPlace := FRememberPlace.Checked;
  Settings.OnTop := FOnTop.Checked;
  Settings.HideControlsAfter := Round(FHideAfter.Value) * 1000;
  Settings.AutoPlay := FAutoPlay.Checked;
  Settings.RememberPositions := FRememberPositions.Checked;
  Settings.SmallStep := Round(FSmallStep.Value);
  Settings.Step := Round(FStep.Value);
  Settings.LargeStep := Round(FLargeStep.Value);
  if FRepeat.ItemIndex >= 0 then
    Settings.RepeatMode := TRepeatMode(FRepeat.ItemIndex);
  Settings.Downmix := FDownmix.Checked;
  if FOutput.ItemIndex > 0 then
    Settings.AudioOutput := AudioOutputPath(FOutput.ItemIndex - 1)
  else
    Settings.AudioOutput := '';
  Settings.Keys := FKeys.Changes;
end;

var
  LastPane: LongInt = 0;

function ShowOptions(Owner: TWindow; var Settings: TPlayerSettings; Keys: TKeyMap): Boolean;
var
  Window: TPreferencesWindow;
  Pages: TOptionsPages;
  Working: TKeyMap;
begin
  Working := TKeyMap.Create;
  Pages := TOptionsPages.Create;
  Window := TPreferencesWindow.CreatePreferences('Options', PageWidth, PageHeight, Owner);
  try
    Working.ApplyChanges(Keys.Changes);
    Pages.FKeys := Working;
    Pages.BuildPlayer(Window.AddPane('Player', 'app-media-player'));
    Pages.BuildPlayback(Window.AddPane('Playback', 'action-play'));
    Pages.BuildKeys(Window.AddPane('Keys', 'device-keyboard'));
    Pages.BuildAudio(Window.AddPane('Audio', 'status-sound-on'));
    Pages.Load(Settings);
    Window.PaneIndex := LastPane;
    Say('options open');
    Result := Window.Execute;
    LastPane := Window.PaneIndex;
    if Result then
    begin
      Pages.Store(Settings);
      Keys.ResetToDefaults;
      Keys.ApplyChanges(Working.Changes);
      Say('options saved');
    end;
  finally
    Window.Free;
    Pages.Free;
    Working.Free;
  end;
end;

end.
