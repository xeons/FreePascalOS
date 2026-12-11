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
  Customize Start Menu (the Start menu page's Customize...): how each
  place shows (as a link, as a menu or not at all, as far as the place
  allows), how the menu behaves (context menus and dragging, new
  programs highlighted, menus opened by resting the pointer, All
  Programs by name, searching files, searching programs and the
  Control Panel, large icons), how many recent programs and recent
  items show, and Use Default Settings. It edits the options given and
  says whether they were kept (OK).

  It says "start-customize" when it opens and "place customize-NAME X Y"
  for its controls (place-KEY, the options by name, programs, items,
  defaults, ok, cancel).
}
unit Desktop.StartMenuCustomize;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Desktop.StartMenuOptions;

{ Shows the dialog over Owner; True with Options changed when OK. }
function CustomizeStartMenu(var Options: TStartMenuOptions; Owner: TWindow): Boolean;

implementation

uses
  SysUtils,
  Windowing.Connection,
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.Toggles,
  Controls.Buttons,
  Controls.ComboBox,
  Desktop.Report;

const
  { Logical units. }
  DialogWidth = 600;
  DialogHeight = 476;
  Margin = 12;
  RowHeight = 28;
  ColumnWidth = 280;
  PlaceLabelWidth = 130;

  ChoiceCaptions: array[TPlaceDisplay] of string = ('Display as a link', 'Display as a menu', 'Don''t display');

type
  TBehaviour = (BehaviourContextMenus, BehaviourHighlightNew, BehaviourHoverOpens, BehaviourSortByName,
    BehaviourSearchFiles, BehaviourSearchPrograms, BehaviourLargeIcons);

const
  BehaviourCaptions: array[TBehaviour] of string = ('Enable context menus and dragging and dropping',
    'Highlight newly installed programs', 'Open submenus when I pause on them with the mouse pointer',
    'Sort All Programs menu by name', 'Search files', 'Search programs and Control Panel', 'Use large icons');
  BehaviourNames: array[TBehaviour] of string = ('context-menus', 'highlight-new', 'hover-opens', 'sort-by-name',
    'search-files', 'search-programs', 'large-icons');

type
  TCustomizeDialog = class(TDialog)
  private
    FPlaces: array[TStartPlace] of TComboBox;
    FBehaviours: array[TBehaviour] of TCheckBox;
    FPrograms: TComboBox;
    FItems: TComboBox;
    FDefaults: TButton;
    procedure DefaultsClicked(Sender: TControl);
    function AddCount(const Caption: string; Top, Most: LongInt): TComboBox;
  public
    constructor CreateCustomize(OwnerWindow: TWindow);
    procedure Load(const Options: TStartMenuOptions);
    procedure Keep(var Options: TStartMenuOptions);
    procedure TellPlaces;
  end;

{ The choices a place allows, in order, and where Display is among them. }
function ChoiceIndex(Place: TStartPlace; Display: TPlaceDisplay): LongInt;
var
  Choice: TPlaceDisplay;
begin
  Result := 0;
  for Choice := Low(TPlaceDisplay) to High(TPlaceDisplay) do
    if Choice in PlaceChoices[Place] then
    begin
      if Choice = Display then
        Exit;
      Inc(Result);
    end;
  Result := 0;
end;

function ChoiceAt(Place: TStartPlace; Index: LongInt): TPlaceDisplay;
var
  Choice: TPlaceDisplay;
begin
  for Choice := Low(TPlaceDisplay) to High(TPlaceDisplay) do
    if Choice in PlaceChoices[Place] then
    begin
      if Index = 0 then
        Exit(Choice);
      Dec(Index);
    end;
  Result := DisplayHidden;
end;

constructor TCustomizeDialog.CreateCustomize(OwnerWindow: TWindow);
var
  Place: TStartPlace;
  Choice: TPlaceDisplay;
  Behaviour: TBehaviour;
  Text: TLabel;
  Top: LongInt;
  Right: LongInt;
begin
  inherited CreateDialog('Customize Start Menu', DialogWidth, DialogHeight, OwnerWindow);
  Text := TLabel.Create(Root);
  Text.Text := 'How the places on the right of the Start menu look:';
  Text.SetBounds(Margin, Margin, ColumnWidth, 20);
  Top := Margin + 26;
  for Place := Low(TStartPlace) to High(TStartPlace) do
  begin
    Text := TLabel.Create(Root);
    Text.Text := PlaceCaptions[Place];
    Text.SetBounds(Margin, Top + 4, PlaceLabelWidth, 20);
    FPlaces[Place] := TComboBox.Create(Root);
    for Choice := Low(TPlaceDisplay) to High(TPlaceDisplay) do
      if Choice in PlaceChoices[Place] then
        FPlaces[Place].Items.Add(ChoiceCaptions[Choice]);
    FPlaces[Place].SetBounds(Margin + PlaceLabelWidth, Top, ColumnWidth - PlaceLabelWidth, 24);
    Inc(Top, RowHeight);
  end;
  Right := 2 * Margin + ColumnWidth;
  Top := Margin;
  for Behaviour := Low(TBehaviour) to High(TBehaviour) do
  begin
    FBehaviours[Behaviour] := TCheckBox.Create(Root);
    FBehaviours[Behaviour].Text := BehaviourCaptions[Behaviour];
    FBehaviours[Behaviour].SetBounds(Right, Top, DialogWidth - Right - Margin, 22);
    Inc(Top, RowHeight);
  end;
  Inc(Top, 10);
  Text := TLabel.Create(Root);
  Text.Text := 'Start menu size';
  Text.SetBounds(Right, Top, 200, 20);
  Inc(Top, 26);
  FPrograms := AddCount('Number of recent programs to display:', Top, MostRecentPrograms);
  Inc(Top, RowHeight + 4);
  FItems := AddCount('Number of recent items to display in recent item lists:', Top, MostRecentItems);
  FDefaults := TButton.Create(Root);
  FDefaults.Text := '&Use Default Settings';
  FDefaults.SetBounds(Margin, DialogHeight - Margin - 26, 160, 26);
  FDefaults.OnClick := @DefaultsClicked;
  AddButton('OK', ResultOk, DialogWidth - Margin - 2 * 84 + 8, DialogHeight - Margin - 26, 76, 26, True);
  AddButton('Cancel', ResultCancel, DialogWidth - Margin - 76, DialogHeight - Margin - 26, 76, 26, False, True);
end;

function TCustomizeDialog.AddCount(const Caption: string; Top, Most: LongInt): TComboBox;
var
  Text: TLabel;
  Count: LongInt;
  Left: LongInt;
begin
  Left := 2 * Margin + ColumnWidth;
  Text := TLabel.Create(Root);
  Text.Text := Caption;
  Text.WordWrap := True;
  Text.SetBounds(Left, Top - 4, DialogWidth - Left - Margin - 72, 36);
  Result := TComboBox.Create(Root);
  for Count := 0 to Most do
    Result.Items.Add(IntToStr(Count));
  Result.SetBounds(DialogWidth - Margin - 64, Top, 64, 24);
end;

procedure TCustomizeDialog.Load(const Options: TStartMenuOptions);
var
  Place: TStartPlace;
begin
  for Place := Low(TStartPlace) to High(TStartPlace) do
    FPlaces[Place].ItemIndex := ChoiceIndex(Place, AllowedDisplay(Place, Options.Places[Place]));
  FBehaviours[BehaviourContextMenus].Checked := Options.ContextMenus;
  FBehaviours[BehaviourHighlightNew].Checked := Options.HighlightNew;
  FBehaviours[BehaviourHoverOpens].Checked := Options.HoverOpens;
  FBehaviours[BehaviourSortByName].Checked := Options.SortByName;
  FBehaviours[BehaviourSearchFiles].Checked := Options.SearchFiles;
  FBehaviours[BehaviourSearchPrograms].Checked := Options.SearchPrograms;
  FBehaviours[BehaviourLargeIcons].Checked := Options.LargeIcons;
  FPrograms.ItemIndex := Options.RecentProgramCount;
  FItems.ItemIndex := Options.RecentItemCount;
end;

procedure TCustomizeDialog.Keep(var Options: TStartMenuOptions);
var
  Place: TStartPlace;
begin
  for Place := Low(TStartPlace) to High(TStartPlace) do
    Options.Places[Place] := ChoiceAt(Place, FPlaces[Place].ItemIndex);
  Options.ContextMenus := FBehaviours[BehaviourContextMenus].Checked;
  Options.HighlightNew := FBehaviours[BehaviourHighlightNew].Checked;
  Options.HoverOpens := FBehaviours[BehaviourHoverOpens].Checked;
  Options.SortByName := FBehaviours[BehaviourSortByName].Checked;
  Options.SearchFiles := FBehaviours[BehaviourSearchFiles].Checked;
  Options.SearchPrograms := FBehaviours[BehaviourSearchPrograms].Checked;
  Options.LargeIcons := FBehaviours[BehaviourLargeIcons].Checked;
  if FPrograms.ItemIndex >= 0 then
    Options.RecentProgramCount := FPrograms.ItemIndex;
  if FItems.ItemIndex >= 0 then
    Options.RecentItemCount := FItems.ItemIndex;
end;

{ The defaults of what this dialog shows (the Start menu page's own
  choices are left as they are). }
procedure TCustomizeDialog.DefaultsClicked(Sender: TControl);
begin
  Say('start-customize defaults');
  Load(DefaultStartMenuOptions);
end;

procedure TCustomizeDialog.TellPlaces;

  procedure Tell(const Name: string; Control: TControl);
  begin
    SayPlace('customize-' + Name, Self, (Control.PixelBounds.Left + Control.PixelBounds.Right) div 2,
      (Control.PixelBounds.Top + Control.PixelBounds.Bottom) div 2);
  end;

var
  Place: TStartPlace;
  Behaviour: TBehaviour;
begin
  PrepareToReceive;
  for Place := Low(TStartPlace) to High(TStartPlace) do
    Tell('place-' + PlaceKeys[Place], FPlaces[Place]);
  for Behaviour := Low(TBehaviour) to High(TBehaviour) do
    Tell(BehaviourNames[Behaviour], FBehaviours[Behaviour]);
  Tell('programs', FPrograms);
  Tell('items', FItems);
  Tell('defaults', FDefaults);
end;

function CustomizeStartMenu(var Options: TStartMenuOptions; Owner: TWindow): Boolean;
var
  Dialog: TCustomizeDialog;
begin
  Dialog := TCustomizeDialog.CreateCustomize(Owner);
  try
    Dialog.Load(Options);
    Say('start-customize');
    Dialog.TellPlaces;
    Result := Dialog.ShowModal = ResultOk;
    if Result then
      Dialog.Keep(Options);
  finally
    Dialog.Free;
  end;
end;

end.
