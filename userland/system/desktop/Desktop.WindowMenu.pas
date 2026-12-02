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
  A window's menu: from a right click on its title bar or Alt+Space
  (the display server asks the shell, EventShellWindowMenu), or a
  Shift+right click on its taskbar button. Restore, Minimize, Maximize,
  snapping to the left or right half, moving it to another virtual
  desktop (or to a new one) or showing it on all of them, and Close;
  what cannot be done is greyed. For several windows of one program
  (its combined button) it offers Restore all, Minimize all and Close
  all.

  It says "place context-ITEM X Y" for its items (lower case, spaces as
  dashes) and "context ITEM" for the one chosen.
}
unit Desktop.WindowMenu;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Window,
  Controls.Menus,
  Desktop.WindowList,
  Desktop.VirtualDesktops;

type
  TWindowMenu = class
  private
    FMenu: TMenuItem;
    FWindows: TLongWordArray;
    FDesktops: TVirtualDesktops;
    procedure Chosen(Item: TMenuItem);
    procedure DesktopChosen(Item: TMenuItem);
    procedure NewDesktopChosen(Item: TMenuItem);
    procedure AllDesktopsChosen(Item: TMenuItem);
    procedure TellPlaces(Owner: TControlWindow; Menu: TMenuItem; List: TObject);
  public
    destructor Destroy; override;
    { Opens the menu of Windows (one, or a program's several) for Owner at
      (Left, Top), screen logical units (kept on the display). }
    procedure Open(Owner: TControlWindow; WindowList: TWindowList; const Windows: TLongWordArray;
      Desktops: TVirtualDesktops; Left, Top: LongInt);
  end;

implementation

uses
  SysUtils,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Shell,
  Windowing.Displays,
  Desktop.Report;

destructor TWindowMenu.Destroy;
begin
  FMenu.Free;
  inherited Destroy;
end;

function AddCommand(Menu: TMenuItem; const Text: string; Command: LongWord; Enabled: Boolean;
  Handler: TMenuItemEvent): TMenuItem;
begin
  Result := Menu.Add(Text, Handler);
  Result.Tag := Command;
  Result.Enabled := Enabled;
end;

procedure TWindowMenu.Open(Owner: TControlWindow; WindowList: TWindowList; const Windows: TLongWordArray;
  Desktops: TVirtualDesktops; Left, Top: LongInt);
var
  Flags: LongWord;
  Index: LongInt;
  Desktop: LongInt;
  Sub: TMenuItem;
  Item: TMenuItem;
  List: TMenuList;
  Width: LongInt;
  Height: LongInt;
begin
  FWindows := Copy(Windows);
  FDesktops := Desktops;
  FreeAndNil(FMenu);
  FMenu := TMenuItem.Create('');
  if Length(Windows) = 0 then
    Exit;
  Flags := 0;
  Desktop := 0;
  Index := WindowList.IndexOf(Windows[0]);
  if Index >= 0 then
  begin
    Flags := WindowList[Index].Flags;
    Desktop := WindowList[Index].Desktop;
  end;
  if Length(Windows) > 1 then
  begin
    AddCommand(FMenu, '&Restore all windows', ManageRestore, True, @Chosen);
    AddCommand(FMenu, 'Mi&nimize all windows', ManageMinimize, True, @Chosen);
    FMenu.AddSeparator;
    AddCommand(FMenu, '&Close all windows', ManageClose, True, @Chosen);
  end
  else
  begin
    AddCommand(FMenu, '&Restore', ManageRestore, (Flags and (ShellWindowMinimized or ShellWindowMaximized)) <> 0,
      @Chosen);
    AddCommand(FMenu, 'Mi&nimize', ManageMinimize, (Flags and ShellWindowMinimized) = 0, @Chosen);
    AddCommand(FMenu, 'Ma&ximize', ManageMaximize, ((Flags and ShellWindowMaximized) = 0) and
      ((Flags and ShellWindowResizable) <> 0), @Chosen);
    AddCommand(FMenu, 'Snap &left', ManageSnapLeft, (Flags and ShellWindowResizable) <> 0, @Chosen);
    AddCommand(FMenu, 'Snap ri&ght', ManageSnapRight, (Flags and ShellWindowResizable) <> 0, @Chosen);
    FMenu.AddSeparator;
    if Desktops <> nil then
    begin
      Sub := FMenu.Add('Move to &desktop');
      for Index := 0 to Desktops.Count - 1 do
      begin
        Item := Sub.Add(Desktops.Name(Index), @DesktopChosen);
        Item.Tag := Index;
        Item.Checked := (Index = Desktop) and ((Flags and ShellWindowAllDesktops) = 0);
        Item.Enabled := Index <> Desktop;
      end;
      Sub.AddSeparator;
      Item := Sub.Add('&New desktop', @NewDesktopChosen);
      Item.Enabled := Desktops.Count < MaximumDesktops;
      Item := FMenu.Add('Show on &all desktops', @AllDesktopsChosen);
      Item.Checked := (Flags and ShellWindowAllDesktops) <> 0;
      FMenu.AddSeparator;
    end;
    AddCommand(FMenu, '&Close', ManageClose, True, @Chosen);
  end;
  MeasurePopupMenu(FMenu, Width, Height);
  KeepOnDisplay(Left, Top, Width, Height);
  List := ShowPopupMenu(Owner, FMenu, Left, Top);
  TellPlaces(Owner, FMenu, List);
end;

procedure TWindowMenu.TellPlaces(Owner: TControlWindow; Menu: TMenuItem; List: TObject);
var
  MenuWindow: TWindow;
  Index: LongInt;
begin
  MenuWindow := TWindow(TMenuList(List).Host.OwnerWindow);
  MenuWindow.PrepareToReceive;
  for Index := 0 to Menu.Count - 1 do
    if not Menu[Index].IsSeparator then
      SayPlace('context-' + LowerCase(StringReplace(Menu[Index].Caption, ' ', '-', [rfReplaceAll])), MenuWindow,
        Scaled(40), Scaled(PopupMenuItemTop(Menu, Index) + Theme.MenuItemHeight div 2));
end;

procedure TWindowMenu.Chosen(Item: TMenuItem);
var
  Index: LongInt;
begin
  Say('context ' + LowerCase(Item.Caption));
  for Index := 0 to High(FWindows) do
    ManageWindow(FWindows[Index], LongWord(Item.Tag));
end;

procedure TWindowMenu.DesktopChosen(Item: TMenuItem);
var
  Index: LongInt;
begin
  Say('context move to desktop ' + IntToStr(Item.Tag + 1));
  for Index := 0 to High(FWindows) do
    ManageWindowWith(FWindows[Index], ManageMoveToDesktop, Item.Tag);
end;

procedure TWindowMenu.NewDesktopChosen(Item: TMenuItem);
var
  Index: LongInt;
  Number: LongInt;
begin
  if FDesktops = nil then
    Exit;
  Number := FDesktops.Count;
  Say('context move to new desktop');
  FDesktops.Add(False);
  for Index := 0 to High(FWindows) do
    ManageWindowWith(FWindows[Index], ManageMoveToDesktop, Number);
end;

procedure TWindowMenu.AllDesktopsChosen(Item: TMenuItem);
var
  Index: LongInt;
begin
  Say('context show on all desktops');
  for Index := 0 to High(FWindows) do
    ManageWindowWith(FWindows[Index], ManageAllDesktops, Ord(not Item.Checked));
end;

end.
