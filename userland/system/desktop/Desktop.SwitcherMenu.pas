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
  The menu of the virtual desktops' switcher (a right click on it): for
  the desktop under the pointer Switch to it, Rename... (a dialog,
  Desktop.RenameDialog) and Remove (its windows join the desktop before
  it); then New desktop and Task view (the overview, OnTaskView).

  It says "place switcher-ITEM X Y" for its items and "context ITEM"
  for the one chosen.
}
unit Desktop.SwitcherMenu;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Window,
  Controls.Menus,
  Desktop.VirtualDesktops;

type
  TSwitcherMenuEvent = procedure of object;

  TSwitcherMenu = class
  private
    FMenu: TMenuItem;
    FDesktops: TVirtualDesktops;
    FDesktop: LongInt;
    FOnTaskView: TSwitcherMenuEvent;
    procedure Chosen(Item: TMenuItem);
  public
    constructor Create(Desktops: TVirtualDesktops);
    destructor Destroy; override;
    { Opens it for Owner at (Left, Top) of the screen, logical units, for
      desktop Desktop (-1: none under the pointer). }
    procedure Open(Owner: TControlWindow; Desktop: LongInt; Left, Top: LongInt);
    property OnTaskView: TSwitcherMenuEvent read FOnTaskView write FOnTaskView;
  end;

implementation

uses
  SysUtils,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Desktop.RenameDialog,
  Desktop.Report;

const
  SwitchTag = 1;
  RenameTag = 2;
  RemoveTag = 3;
  NewTag = 4;
  TaskViewTag = 5;

constructor TSwitcherMenu.Create(Desktops: TVirtualDesktops);
begin
  inherited Create;
  FDesktops := Desktops;
end;

destructor TSwitcherMenu.Destroy;
begin
  FMenu.Free;
  inherited Destroy;
end;

procedure TSwitcherMenu.Open(Owner: TControlWindow; Desktop: LongInt; Left, Top: LongInt);
var
  Item: TMenuItem;
  List: TMenuList;
  Index: LongInt;
  MenuWindow: TWindow;
begin
  FDesktop := Desktop;
  FreeAndNil(FMenu);
  FMenu := TMenuItem.Create('');
  if Desktop >= 0 then
  begin
    Item := FMenu.Add('&Switch to ' + FDesktops.Name(Desktop), @Chosen);
    Item.Tag := SwitchTag;
    Item.Enabled := Desktop <> FDesktops.Current;
    FMenu.Add('&Rename...', @Chosen).Tag := RenameTag;
    Item := FMenu.Add('Re&move', @Chosen);
    Item.Tag := RemoveTag;
    Item.Enabled := FDesktops.Count > 1;
    FMenu.AddSeparator;
  end;
  Item := FMenu.Add('&New desktop', @Chosen);
  Item.Tag := NewTag;
  Item.Enabled := FDesktops.Count < MaximumDesktops;
  FMenu.Add('&Task view', @Chosen).Tag := TaskViewTag;
  List := ShowPopupMenu(Owner, FMenu, Left, Top);
  MenuWindow := TWindow(List.Host.OwnerWindow);
  MenuWindow.PrepareToReceive;
  for Index := 0 to FMenu.Count - 1 do
    if not FMenu[Index].IsSeparator then
      SayPlace('switcher-' + LowerCase(StringReplace(FMenu[Index].Caption, ' ', '-', [rfReplaceAll])), MenuWindow,
        Scaled(40), Scaled(PopupMenuItemTop(FMenu, Index) + Theme.MenuItemHeight div 2));
end;

procedure TSwitcherMenu.Chosen(Item: TMenuItem);
var
  NewName: string;
begin
  Say('context ' + LowerCase(Item.Caption));
  case Item.Tag of
    SwitchTag:
      FDesktops.Switch(FDesktop);
    RenameTag:
      if AskDesktopName(FDesktops.Name(FDesktop), NewName) then
        FDesktops.Rename(FDesktop, NewName);
    RemoveTag:
      FDesktops.Remove(FDesktop);
    NewTag:
      FDesktops.Add(True);
    TaskViewTag:
      if Assigned(FOnTaskView) then
        FOnTaskView();
  end;
end;

end.
