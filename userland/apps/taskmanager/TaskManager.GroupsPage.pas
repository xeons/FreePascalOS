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
  The Groups tab: the named scheduling groups as a tree, live - how much
  of a processor each used lately, its weight, its cap, its members and
  whether the cap holds it back now (SystemPanels.GroupList, the same
  list as the Control Panel's Processors page) - with New, Edit and
  Delete going through the same dialogs (SystemPanels.GroupDialog: an
  administrator's). A process joins a group from the Processes tab's
  menu (Move to group).
}
unit TaskManager.GroupsPage;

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
  TGroupsPage = class(TControl)
  private
    FWindow: TControlWindow;
    FList: TSchedulingGroupList;
    FEmpty: TLabel;
    FNewButton: TButton;
    FEditButton: TButton;
    FDeleteButton: TButton;
    FLastSaid: string;
    procedure NewClicked(Sender: TControl);
    procedure EditClicked(Sender: TControl);
    procedure DeleteClicked(Sender: TControl);
    procedure ListChanged(Sender: TControl);
    procedure UpdateButtons;
  protected
    procedure Layout; override;
  public
    constructor CreatePage(AParent: TControl; Window: TControlWindow);
    { Reads the groups again (every look). }
    procedure Update;
    procedure TellPlaces;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Windowing.Connection,
  SystemPanels.GroupDialog,
  TaskManager.Output;

const
  { Logical units. }
  Margin = 6;
  ButtonWidth = 90;
  ButtonHeight = 24;

constructor TGroupsPage.CreatePage(AParent: TControl; Window: TControlWindow);
begin
  inherited Create(AParent);
  FWindow := Window;
  FList := TSchedulingGroupList.Create(Self);
  FList.OnChange := @ListChanged;
  FList.OnActivate := @EditClicked;
  FEmpty := TLabel.Create(Self);
  FEmpty.ShowsMnemonic := False;
  FEmpty.Text := 'No scheduling groups. New makes one; a service gets one from its cpu-weight or cpu-max.';
  FNewButton := TButton.Create(Self);
  FNewButton.Text := '&New Group...';
  FNewButton.OnClick := @NewClicked;
  FEditButton := TButton.Create(Self);
  FEditButton.Text := 'E&dit...';
  FEditButton.OnClick := @EditClicked;
  FDeleteButton := TButton.Create(Self);
  FDeleteButton.Text := 'De&lete';
  FDeleteButton.OnClick := @DeleteClicked;
end;

procedure TGroupsPage.Layout;
var
  Width, Height, BarTop: LongInt;
begin
  Width := Unscaled(RectangleWidth(PixelBounds));
  Height := Unscaled(RectangleHeight(PixelBounds));
  BarTop := Height - Margin - ButtonHeight;
  FList.AssignBounds(Margin, Margin, Width - 2 * Margin, BarTop - 2 * Margin);
  FEmpty.AssignBounds(Margin + 8, Margin + 30, Width - 2 * Margin - 16, 18);
  FNewButton.AssignBounds(Margin, BarTop, ButtonWidth + 10, ButtonHeight);
  FEditButton.AssignBounds(Margin + ButtonWidth + 16, BarTop, ButtonWidth, ButtonHeight);
  FDeleteButton.AssignBounds(Margin + 2 * ButtonWidth + 22, BarTop, ButtonWidth, ButtonHeight);
  inherited Layout;
end;

procedure TGroupsPage.UpdateButtons;
var
  Group: TAbiSchedulingGroup;
begin
  FEditButton.Enabled := FList.ChosenGroup(Group);
  FDeleteButton.Enabled := FEditButton.Enabled;
end;

procedure TGroupsPage.Update;
var
  Index: LongInt;
  Lines: string;
  Group: TAbiSchedulingGroup;
begin
  FList.Refresh;
  FEmpty.Visible := Length(FList.Groups) = 0;
  UpdateButtons;
  if not Parent.Visible then
    Exit;
  { "group NAME USED WEIGHT QUOTA PERIOD MEMBERS THROTTLED" when they
    change. }
  Lines := '';
  for Index := 0 to High(FList.Groups) do
  begin
    Group := FList.Groups[Index];
    Lines := Lines + Format('group %s %d %d %d %d %d %d'#10, [StrPas(@Group.Name[0]), Group.UsedThousandths,
      Group.Weight, Group.QuotaNanoseconds, Group.PeriodNanoseconds, Group.Members + Group.Children, Group.Throttled]);
  end;
  if Lines = '' then
    Lines := 'groups none'#10;
  if Lines <> FLastSaid then
  begin
    FLastSaid := Lines;
    Say(Copy(Lines, 1, Length(Lines) - 1));
  end;
end;

procedure TGroupsPage.ListChanged(Sender: TControl);
begin
  UpdateButtons;
end;

procedure TGroupsPage.NewClicked(Sender: TControl);
var
  Group: TAbiSchedulingGroup;
  ParentId: LongWord;
begin
  ParentId := 0;
  if FList.ChosenGroup(Group) then
    ParentId := Group.Id;
  if CreateGroupWithDialog(FWindow, ParentId) then
    Update;
end;

procedure TGroupsPage.EditClicked(Sender: TControl);
var
  Group: TAbiSchedulingGroup;
begin
  if FList.ChosenGroup(Group) and EditGroupWithDialog(FWindow, Group) then
    Update;
end;

procedure TGroupsPage.DeleteClicked(Sender: TControl);
var
  Group: TAbiSchedulingGroup;
begin
  if FList.ChosenGroup(Group) and DeleteGroupAsked(FWindow, Group) then
    Update;
end;

procedure TGroupsPage.TellPlaces;
var
  Index: LongInt;
  Cell: TRectangle;
begin
  SayControlPlace('group-new', FWindow, FNewButton);
  SayControlPlace('group-edit', FWindow, FEditButton);
  SayControlPlace('group-delete', FWindow, FDeleteButton);
  for Index := 0 to FList.RowCount - 1 do
  begin
    Cell := FList.ItemBounds(Index);
    SayPlace('group-row-' + Trim(FList.Cells[Index, 0]), FWindow, FList.PixelBounds.Left + Cell.Left + Scaled(30),
      FList.PixelBounds.Top + (Cell.Top + Cell.Bottom) div 2);
  end;
end;

end.
