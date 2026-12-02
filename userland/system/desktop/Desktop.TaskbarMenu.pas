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
  The taskbar's own menu (a right click where no button is): Toolbars
  (the virtual desktops' switcher, shown or not), Cascade windows, Show
  windows stacked, Show windows side by side, Show the desktop, Task
  Manager, Lock the taskbar (ticked while locked) and Properties. What
  each does is the taskbar's (OnChosen with the command).

  It says "place taskbar-ITEM X Y" for its items (taskbar-task-manager,
  taskbar-lock-the-taskbar...) and "context ITEM" for the one chosen.
}
unit Desktop.TaskbarMenu;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Window,
  Controls.Menus;

type
  TTaskbarCommand = (CommandDesktopSwitcher, CommandCascade, CommandStacked, CommandSideBySide, CommandShowDesktop,
    CommandTaskManager, CommandLock, CommandProperties);
  TTaskbarCommandEvent = procedure(Command: TTaskbarCommand) of object;

  TTaskbarMenu = class
  private
    FMenu: TMenuItem;
    FOnChosen: TTaskbarCommandEvent;
    procedure Chosen(Item: TMenuItem);
    function AddCommand(Menu: TMenuItem; const Text: string; Command: TTaskbarCommand): TMenuItem;
  public
    destructor Destroy; override;
    { Opens it for the taskbar Owner at (Left, Top) of the screen (logical
      units; it is kept next to the taskbar). }
    procedure Open(Owner: TControlWindow; Left, Top: LongInt; Locked, SwitcherShown: Boolean);
    property OnChosen: TTaskbarCommandEvent read FOnChosen write FOnChosen;
  end;

implementation

uses
  SysUtils,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Displays,
  Desktop.TaskbarOptions,
  Desktop.TaskbarPlace,
  Desktop.Report;

destructor TTaskbarMenu.Destroy;
begin
  FMenu.Free;
  inherited Destroy;
end;

function TTaskbarMenu.AddCommand(Menu: TMenuItem; const Text: string; Command: TTaskbarCommand): TMenuItem;
begin
  Result := Menu.Add(Text, @Chosen);
  Result.Tag := Ord(Command);
end;

procedure TTaskbarMenu.Open(Owner: TControlWindow; Left, Top: LongInt; Locked, SwitcherShown: Boolean);
var
  Toolbars: TMenuItem;
  List: TMenuList;
  MenuWindow: TWindow;
  Width: LongInt;
  Height: LongInt;
  Index: LongInt;
  MenuLeft: LongInt;
  MenuTop: LongInt;
begin
  FreeAndNil(FMenu);
  FMenu := TMenuItem.Create('');
  Toolbars := FMenu.Add('&Toolbars');
  AddCommand(Toolbars, '&Virtual desktops', CommandDesktopSwitcher).Checked := SwitcherShown;
  FMenu.AddSeparator;
  AddCommand(FMenu, 'Ca&scade windows', CommandCascade);
  AddCommand(FMenu, 'Show windows stac&ked', CommandStacked);
  AddCommand(FMenu, 'Show windows side by s&ide', CommandSideBySide);
  AddCommand(FMenu, 'Show the &desktop', CommandShowDesktop);
  FMenu.AddSeparator;
  AddCommand(FMenu, 'Task &Manager', CommandTaskManager);
  FMenu.AddSeparator;
  AddCommand(FMenu, '&Lock the taskbar', CommandLock).Checked := Locked;
  AddCommand(FMenu, 'P&roperties', CommandProperties);
  MeasurePopupMenu(FMenu, Width, Height);
  PlaceNextToTaskbarAt(Left, Top, Width, Height, MenuLeft, MenuTop);
  { Starting where the pointer is along the taskbar, not centred on it. }
  if IsHorizontal(TaskbarEdge) then
  begin
    MenuLeft := Left;
    KeepOnDisplay(MenuLeft, MenuTop, Width, Height);
  end;
  List := ShowPopupMenu(Owner, FMenu, MenuLeft, MenuTop);
  MenuWindow := TWindow(List.Host.OwnerWindow);
  MenuWindow.PrepareToReceive;
  for Index := 0 to FMenu.Count - 1 do
    if not FMenu[Index].IsSeparator then
      SayPlace('taskbar-' + LowerCase(StringReplace(FMenu[Index].Caption, ' ', '-', [rfReplaceAll])), MenuWindow,
        Scaled(40), Scaled(PopupMenuItemTop(FMenu, Index) + Theme.MenuItemHeight div 2));
end;

procedure TTaskbarMenu.Chosen(Item: TMenuItem);
begin
  Say('context ' + LowerCase(Item.Caption));
  if Assigned(FOnChosen) then
    FOnChosen(TTaskbarCommand(Item.Tag));
end;

end.
