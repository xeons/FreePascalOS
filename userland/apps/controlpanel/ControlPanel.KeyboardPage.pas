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
  The Keyboard page: the layouts, the keys that switch between them, the
  delay before a held key repeats and how fast it then repeats (a slider
  and a numeric up/down box each, kept together), and a box to try them
  in.

  The layouts are the layout files (Sys.KeyboardLayoutFiles), many, so a
  box above the list finds them by name or description. The chosen row
  is the layout typed with first; checked ones are those the switching
  keys go on to (at most MaximumKeyboardLayoutSlots with the chosen
  one), in the list's order. Applying gives them to the display server
  (which asks the kernel: the next key typed anywhere uses them) and
  keeps them in the user's settings (Configuration.KeyboardSettings),
  where the session manager finds them at the next login.

  For the session test the page says "keyboard find TEXT" and tells its
  places again when the found rows change (keyboard-layout-NAME for each
  row shown).
}
unit ControlPanel.KeyboardPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Keyboard,
  Sys.KeyboardLayoutFiles,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.CheckedListBox,
  Controls.ComboBox,
  Controls.EditBox,
  Controls.Slider,
  Controls.NumericUpDown,
  ControlPanel.Pages;

type
  TKeyboardPage = class(TSettingsPage)
  private
    FFind: TEditBox;
    FLayouts: TCheckedListBox;
    { Every layout file, and whether each is switched to; the rows shown
      (FShown: indexes into them). }
    FAll: TKeyboardLayoutListings;
    FSwitchedTo: array of Boolean;
    FShown: array of Integer;
    FChosen: string;
    FSwitchKeys: TComboBox;
    FDelay: TSlider;
    FDelayValue: TNumericUpDown;
    FRate: TSlider;
    FRateValue: TNumericUpDown;
    FTryBox: TEditBox;
    FShowing: Boolean;
    procedure FindChanged(Sender: TControl);
    procedure LayoutChosen(Sender: TControl);
    procedure LayoutChecked(Sender: TControl; Index: LongInt; Checked: Boolean);
    procedure SliderChanged(Sender: TControl);
    procedure ValueBoxChanged(Sender: TControl);
    procedure TryBoxChanged(Sender: TControl);
    procedure ShowRows;
    procedure ShowValues;
    procedure ShowSettings(const Settings: TKeyboardSettings);
    function IndexOfLayout(const Name: string): Integer;
    function WantedLayouts: TStringArray;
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
  Windowing.Connection,
  Windowing.KeyboardSettings,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.KeyboardSettings,
  Controls.MessageBoxes,
  ControlPanel.Report;

const
  SliderLeft = PageMargin + LabelWidth;
  SliderWidth = 170;
  ValueLeft = SliderLeft + SliderWidth + 10;
  ValueWidth = 56;
  UnitLeft = ValueLeft + ValueWidth + 4;
  { The delay goes in quarter seconds, what PS/2 keyboards can do. }
  DelayStep = 250;
  SwitchKeysCaptions: array[KeyboardSwitchNone..KeyboardSwitchLast] of string =
    ('No keys', 'Alt+Shift', 'Ctrl+Shift', 'Super+Space');

function AddCaption(Page: TControl; const Text: string; Top: LongInt; Anchors: TAnchors): TLabel;
begin
  Result := TLabel.Create(Page);
  Result.Text := Text;
  Result.SetBounds(PageMargin, Top, LabelWidth - 6, 18);
  Result.Anchors := Anchors;
end;

procedure AddUnit(Page: TControl; const Text: string; Top: LongInt);
var
  Caption: TLabel;
begin
  Caption := TLabel.Create(Page);
  Caption.ShowsMnemonic := False;
  Caption.Text := Text;
  Caption.SetBounds(UnitLeft, Top, PageWidth - PageMargin - UnitLeft, 18);
  Caption.Anchors := StretchAcrossBottom;
end;

constructor TKeyboardPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Keys: LongWord;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  { Made as tall as what is on it: the list of layouts takes what more
    there is. }
  SetDesignSize(PageWidth, 324);
  FAll := ListKeyboardLayoutFiles;
  SetLength(FSwitchedTo, Length(FAll));
  AddCaption(Self, '&Find a layout:', 30, [akLeft, akTop]);
  FFind := TEditBox.Create(Self);
  FFind.SetBounds(SliderLeft, 28, PageWidth - SliderLeft - PageMargin, 22);
  FFind.Anchors := StretchAcross;
  FFind.OnChange := @FindChanged;
  AddCaption(Self, '&Layouts:', 60, [akLeft, akTop]);
  FLayouts := TCheckedListBox.Create(Self);
  FLayouts.SetBounds(SliderLeft, 58, PageWidth - SliderLeft - PageMargin, 96);
  FLayouts.Anchors := StretchBoth;
  FLayouts.OnChange := @LayoutChosen;
  FLayouts.OnItemCheck := @LayoutChecked;
  AddCaption(Self, '&Switch with:', 170, KeepBottomLeft);
  FSwitchKeys := TComboBox.Create(Self);
  FSwitchKeys.SetBounds(SliderLeft, 168, 160, 22);
  FSwitchKeys.Anchors := KeepBottomLeft;
  for Keys := KeyboardSwitchNone to KeyboardSwitchLast do
    FSwitchKeys.Items.Add(SwitchKeysCaptions[Keys]);
  FSwitchKeys.OnChange := @ControlChanged;

  AddCaption(Self, 'Repeat &delay:', 202, KeepBottomLeft);
  FDelay := TSlider.Create(Self);
  FDelay.SetBounds(SliderLeft, 200, SliderWidth, 30);
  FDelay.Anchors := KeepBottomLeft;
  FDelay.SetRange(MinimumKeyRepeatDelay div DelayStep, MaximumKeyRepeatDelay div DelayStep);
  FDelay.TickStep := 1;
  FDelay.PageStep := 1;
  FDelay.OnChange := @SliderChanged;
  FDelayValue := TNumericUpDown.Create(Self);
  FDelayValue.SetBounds(ValueLeft, 204, ValueWidth, 22);
  FDelayValue.Anchors := KeepBottomLeft;
  FDelayValue.SetRange(MinimumKeyRepeatDelay, MaximumKeyRepeatDelay);
  FDelayValue.Increment := DelayStep;
  FDelayValue.OnValueChanged := @ValueBoxChanged;
  AddUnit(Self, 'ms', 206);
  AddCaption(Self, 'Repeat &rate:', 246, KeepBottomLeft);
  FRate := TSlider.Create(Self);
  FRate.SetBounds(SliderLeft, 244, SliderWidth, 30);
  FRate.Anchors := KeepBottomLeft;
  FRate.SetRange(MinimumKeyRepeatRate, MaximumKeyRepeatRate);
  FRate.TickStep := 4;
  FRate.PageStep := 4;
  FRate.OnChange := @SliderChanged;
  FRateValue := TNumericUpDown.Create(Self);
  FRateValue.SetBounds(ValueLeft, 248, ValueWidth, 22);
  FRateValue.Anchors := KeepBottomLeft;
  FRateValue.SetRange(MinimumKeyRepeatRate, MaximumKeyRepeatRate);
  FRateValue.OnValueChanged := @ValueBoxChanged;
  AddUnit(Self, 'a second', 250);
  AddCaption(Self, '&Try them here:', 290, KeepBottomLeft);
  FTryBox := TEditBox.Create(Self);
  FTryBox.SetBounds(SliderLeft, 288, PageWidth - SliderLeft - PageMargin, 22);
  FTryBox.Anchors := StretchAcrossBottom;
  FTryBox.OnChange := @TryBoxChanged;
  ShowRows;
end;

function TKeyboardPage.IndexOfLayout(const Name: string): Integer;
begin
  for Result := 0 to High(FAll) do
    if FAll[Result].Name = Name then
      Exit;
  Result := -1;
end;

function Matches(const Listing: TKeyboardLayoutListing; const Wanted: string): Boolean;
begin
  Result := (Wanted = '') or (Pos(Wanted, LowerCase(Listing.Name)) = 1) or
    (Pos(Wanted, LowerCase(Listing.Description)) > 0);
end;

{ The rows the find box lets through, checked and chosen as they are. }
procedure TKeyboardPage.ShowRows;
var
  Wanted: string;
  Index: Integer;
  Row: Integer;
begin
  FShowing := True;
  Wanted := LowerCase(Trim(FFind.Text));
  FShown := nil;
  FLayouts.Items.BeginUpdate;
  FLayouts.Items.Clear;
  for Index := 0 to High(FAll) do
    if Matches(FAll[Index], Wanted) then
    begin
      SetLength(FShown, Length(FShown) + 1);
      FShown[High(FShown)] := Index;
      FLayouts.Items.Add(FAll[Index].Description + ' (' + FAll[Index].Name + ')');
    end;
  FLayouts.Items.EndUpdate;
  FLayouts.ItemIndex := -1;
  for Row := 0 to High(FShown) do
  begin
    FLayouts.Checked[Row] := FSwitchedTo[FShown[Row]] or (FAll[FShown[Row]].Name = FChosen);
    if FAll[FShown[Row]].Name = FChosen then
      FLayouts.ItemIndex := Row;
  end;
  FShowing := False;
end;

procedure TKeyboardPage.FindChanged(Sender: TControl);
begin
  ShowRows;
  Say('keyboard find ' + Trim(FFind.Text));
  TellPlaces;
end;

{ The chosen layout is always switched to. }
procedure TKeyboardPage.LayoutChosen(Sender: TControl);
begin
  if FShowing or (FLayouts.ItemIndex < 0) then
    Exit;
  FChosen := FAll[FShown[FLayouts.ItemIndex]].Name;
  FShowing := True;
  FLayouts.Checked[FLayouts.ItemIndex] := True;
  FShowing := False;
  MarkModified;
end;

procedure TKeyboardPage.LayoutChecked(Sender: TControl; Index: LongInt; Checked: Boolean);
begin
  if FShowing or (Index < 0) or (Index > High(FShown)) then
    Exit;
  FSwitchedTo[FShown[Index]] := Checked;
  MarkModified;
end;

procedure TKeyboardPage.TryBoxChanged(Sender: TControl);
begin
  { What the keys typed, so a test can see the layout at work. }
  Say('typed ' + FTryBox.Text);
end;

function TKeyboardPage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := KeyboardSettingsGroup;
end;

function TKeyboardPage.PageName: string;
begin
  Result := 'keyboard';
end;

procedure TKeyboardPage.ShowValues;
begin
  FDelayValue.Value := FDelay.Position * DelayStep;
  FRateValue.Value := FRate.Position;
end;

{ A value typed or stepped moves its slider (which marks the page
  modified); a delay between the quarter seconds goes to the nearest. }
procedure TKeyboardPage.ValueBoxChanged(Sender: TControl);
begin
  if Sender = FDelayValue then
  begin
    FDelay.Position := (FDelayValue.IntegerValue + DelayStep div 2) div DelayStep;
    FDelayValue.Value := FDelay.Position * DelayStep;
  end
  else
    FRate.Position := FRateValue.IntegerValue;
end;

procedure TKeyboardPage.SliderChanged(Sender: TControl);
begin
  ShowValues;
  MarkModified;
end;

procedure TKeyboardPage.LoadSettings;
var
  Settings: TKeyboardSettings;
begin
  AskKeyboardSettings(Settings);
  ShowSettings(Settings);
end;

{ Changed elsewhere: what the user's settings say now, which the session
  manager gives the display server (it may not have them yet). }
procedure TKeyboardPage.ReloadSettings(const Group: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  ShowSettings(RememberedKeyboardSettings(Store));
  Store.Free;
end;

procedure TKeyboardPage.ShowSettings(const Settings: TKeyboardSettings);
var
  Index: Integer;
  Names: TStringArray;
begin
  FChosen := Settings.Layout;
  for Index := 0 to High(FSwitchedTo) do
    FSwitchedTo[Index] := False;
  Names := SwitchListOf(Settings);
  for Index := 0 to High(Names) do
    if IndexOfLayout(Names[Index]) >= 0 then
      FSwitchedTo[IndexOfLayout(Names[Index])] := True;
  ShowRows;
  if Settings.SwitchKeys <= KeyboardSwitchLast then
    FSwitchKeys.ItemIndex := Settings.SwitchKeys;
  FDelay.Position := (Settings.RepeatDelay + DelayStep div 2) div DelayStep;
  FRate.Position := Settings.RepeatRate;
  ShowValues;
end;

{ The chosen layout first, then the checked ones in the list's order (as
  many as the kernel holds). }
function TKeyboardPage.WantedLayouts: TStringArray;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := FChosen;
  for Index := 0 to High(FAll) do
    if FSwitchedTo[Index] and (FAll[Index].Name <> FChosen) and (Length(Result) < MaximumKeyboardLayoutSlots) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := FAll[Index].Name;
    end;
end;

function TKeyboardPage.Apply: Boolean;
var
  Wanted: TKeyboardSettings;
  Applied: TKeyboardSettings;
  Store: TSettings;
begin
  Result := True;
  if FChosen = '' then
    Exit;
  Wanted := NewKeyboardSettings(FChosen);
  Wanted.Layouts := WantedLayouts;
  if FSwitchKeys.ItemIndex >= 0 then
    Wanted.SwitchKeys := LongWord(FSwitchKeys.ItemIndex);
  Wanted.RepeatDelay := FDelay.Position * DelayStep;
  Wanted.RepeatRate := FRate.Position;
  Result := ChangeKeyboardSettings(Wanted, Applied);
  if not Result then
  begin
    ShowMessageBox('Keyboard', 'The display server did not take the keyboard settings.', MessageOk, SignError,
      Window);
    Exit;
  end;
  Store := OpenSettings;
  if Store.HasScope(ScopeUser) then
  begin
    RememberKeyboardSettings(Store, Applied);
    Store.Flush;
  end;
  Store.Free;
  Say(Format('applied keyboard layout %s, layouts %s, switch %s, repeat delay %d, rate %d', [Applied.Layout,
    JoinLayoutNames(SwitchListOf(Applied)), SwitchKeysName(Applied.SwitchKeys), Applied.RepeatDelay,
    Applied.RepeatRate]));
  inherited Apply;
end;

{ The rows shown in the list now (a row scrolled out of it has no
  place). }
procedure TKeyboardPage.TellPlaces;
var
  Row: Integer;
  RowMiddle: LongInt;
begin
  SayControlPlace('keyboard-find', Window, FFind);
  for Row := FLayouts.TopIndex to FLayouts.TopIndex + FLayouts.VisibleCount - 1 do
  begin
    if Row > High(FShown) then
      Break;
    RowMiddle := 2 + (Row - FLayouts.TopIndex) * FLayouts.ItemHeight + FLayouts.ItemHeight div 2;
    SayPlace('keyboard-layout-' + FAll[FShown[Row]].Name, Window, FLayouts, Scaled(60), RowMiddle);
  end;
  SayControlPlace('keyboard-switch', Window, FSwitchKeys);
  SayControlPlace('keyboard-try', Window, FTryBox);
end;

end.
