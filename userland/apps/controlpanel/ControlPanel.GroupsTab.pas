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
  The Processors page's Groups tab: the named scheduling groups as a
  tree (SystemPanels.GroupList: weight, cap, use, members, throttling),
  kept up to date, and New, Edit and Delete, which make the changes at
  once through the shared dialogs (SystemPanels.GroupDialog: an
  administrator's). A service's group comes from its definition's
  cpu-weight and cpu-max (service.NAME).
}
unit ControlPanel.GroupsTab;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  SystemPanels.GroupList;

type
  TGroupsTab = class(TControl)
  private
    FWindow: TControlWindow;
    FList: TSchedulingGroupList;
    FNewButton: TButton;
    FEditButton: TButton;
    FDeleteButton: TButton;
    FNote: TLabel;
    FLastSaid: string;
    procedure NewClicked(Sender: TControl);
    procedure EditClicked(Sender: TControl);
    procedure DeleteClicked(Sender: TControl);
    procedure ListChanged(Sender: TControl);
    procedure UpdateButtons;
  protected
    procedure Layout; override;
  public
    constructor CreateTab(AParent: TControl; AWindow: TControlWindow);
    procedure Refresh;
    procedure TellPlaces;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Windowing.Connection,
  SystemPanels.GroupDialog,
  ControlPanel.Report;

const
  ButtonWidth = 74;
  ButtonHeight = 24;
  { Logical units: the least the note is given beside the buttons. }
  NarrowestNote = 120;

constructor TGroupsTab.CreateTab(AParent: TControl; AWindow: TControlWindow);
begin
  inherited Create(AParent);
  FWindow := AWindow;
  FList := TSchedulingGroupList.Create(Self);
  FList.OnChange := @ListChanged;
  FList.OnActivate := @EditClicked;
  FNewButton := TButton.Create(Self);
  FNewButton.Text := '&New...';
  FNewButton.OnClick := @NewClicked;
  FEditButton := TButton.Create(Self);
  FEditButton.Text := '&Edit...';
  FEditButton.OnClick := @EditClicked;
  FDeleteButton := TButton.Create(Self);
  FDeleteButton.Text := '&Delete';
  FDeleteButton.OnClick := @DeleteClicked;
  FNote := TLabel.Create(Self);
  FNote.ShowsMnemonic := False;
  FNote.Text := 'Services: cpu-weight and cpu-max in their definitions.';
  FNote.WordWrap := True;
end;

procedure TGroupsTab.Layout;
var
  Width, Height, BarTop, NoteLeft, NoteWidth, NoteHeight, BarHeight: LongInt;
begin
  Width := Unscaled(RectangleWidth(PixelBounds));
  Height := Unscaled(RectangleHeight(PixelBounds));
  { The note beside the buttons, wrapped to the width there is (under
    them, across, when that is too narrow); the list takes the rest. }
  NoteLeft := 4 + 3 * (ButtonWidth + 6) + 4;
  NoteWidth := Width - NoteLeft - 4;
  if NoteWidth < NarrowestNote then
  begin
    NoteLeft := 4;
    NoteWidth := Width - 8;
    NoteHeight := FNote.WrappedHeight(NoteWidth);
    BarHeight := ButtonHeight + 4 + NoteHeight;
    BarTop := Height - BarHeight - 4;
    FNote.AssignBounds(NoteLeft, BarTop + ButtonHeight + 4, NoteWidth, NoteHeight);
  end
  else
  begin
    NoteHeight := FNote.WrappedHeight(NoteWidth);
    BarHeight := ButtonHeight;
    if NoteHeight + 4 > BarHeight then
      BarHeight := NoteHeight + 4;
    BarTop := Height - BarHeight - 4;
    FNote.AssignBounds(NoteLeft, BarTop + 4, NoteWidth, NoteHeight);
  end;
  FList.AssignBounds(4, 4, Width - 8, BarTop - 8);
  FNewButton.AssignBounds(4, BarTop, ButtonWidth, ButtonHeight);
  FEditButton.AssignBounds(4 + ButtonWidth + 6, BarTop, ButtonWidth, ButtonHeight);
  FDeleteButton.AssignBounds(4 + 2 * (ButtonWidth + 6), BarTop, ButtonWidth, ButtonHeight);
  inherited Layout;
end;

procedure TGroupsTab.UpdateButtons;
var
  Group: TAbiSchedulingGroup;
begin
  FEditButton.Enabled := FList.ChosenGroup(Group);
  FDeleteButton.Enabled := FEditButton.Enabled;
end;

procedure TGroupsTab.Refresh;
var
  Index: Integer;
  Lines: string;
begin
  FList.Refresh;
  UpdateButtons;
  { "group NAME WEIGHT QUOTA MEMBERS" when the groups change. }
  Lines := '';
  for Index := 0 to High(FList.Groups) do
    Lines := Lines + Format('group %s %d %d %d'#10, [StrPas(@FList.Groups[Index].Name[0]), FList.Groups[Index].Weight,
      FList.Groups[Index].QuotaNanoseconds, FList.Groups[Index].Members]);
  if Lines <> FLastSaid then
  begin
    FLastSaid := Lines;
    if Lines = '' then
      Say('groups none')
    else
      Say(Copy(Lines, 1, Length(Lines) - 1));
  end;
end;

procedure TGroupsTab.ListChanged(Sender: TControl);
begin
  UpdateButtons;
end;

procedure TGroupsTab.NewClicked(Sender: TControl);
var
  Group: TAbiSchedulingGroup;
  ParentId: LongWord;
begin
  ParentId := 0;
  if FList.ChosenGroup(Group) then
    ParentId := Group.Id;
  if CreateGroupWithDialog(FWindow, ParentId) then
    Refresh;
end;

procedure TGroupsTab.EditClicked(Sender: TControl);
var
  Group: TAbiSchedulingGroup;
begin
  if FList.ChosenGroup(Group) and EditGroupWithDialog(FWindow, Group) then
    Refresh;
end;

procedure TGroupsTab.DeleteClicked(Sender: TControl);
var
  Group: TAbiSchedulingGroup;
begin
  if FList.ChosenGroup(Group) and DeleteGroupAsked(FWindow, Group) then
    Refresh;
end;

procedure TGroupsTab.TellPlaces;
begin
  SayControlPlace('groups-new', FWindow, FNewButton);
  SayControlPlace('groups-edit', FWindow, FEditButton);
  SayControlPlace('groups-delete', FWindow, FDeleteButton);
  SayControlPlace('groups-list', FWindow, FList);
end;

end.
