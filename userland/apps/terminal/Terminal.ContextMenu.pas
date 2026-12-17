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
  The terminal's context menu (a right click on its text): Copy, Paste
  and Select All, then Font... and the text's and background's colours.

  Font... is the system's font dialog showing only monospaced families
  (the grid needs every character as wide as the next) with their sizes
  and the text colour; Text Color... and Background Color... the colour
  dialog. What is chosen goes to the user's settings (Terminal.
  Settings), which every open terminal takes at once.
}
unit Terminal.ContextMenu;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base;

type
  TTerminalCommand = (TerminalCopy, TerminalPaste, TerminalSelectAll, TerminalFont, TerminalTextColor,
    TerminalBackgroundColor);
  TTerminalCommands = set of TTerminalCommand;
  TTerminalCommandEvent = procedure(Command: TTerminalCommand) of object;

{ Opens the menu at (X, Y) of Control (pixels), Enabled's items
  available; Handler gets the chosen command. }
procedure ShowTerminalMenu(Control: TControl; X, Y: LongInt; Enabled: TTerminalCommands;
  Handler: TTerminalCommandEvent);
{ The font and colour commands: a dialog, its choice remembered. }
procedure RunAppearanceCommand(Command: TTerminalCommand; Control: TControl);

implementation

uses
  Drawing.Colors,
  Windowing.Windows,
  Windowing.Connection,
  Controls.Window,
  Controls.Menus,
  Controls.ControlLooks,
  Controls.FontDialog,
  Controls.ColorDialog,
  Terminal.Cells,
  Terminal.Settings,
  Terminal.View;

type
  TTerminalMenuChooser = class
  public
    Handler: TTerminalCommandEvent;
    procedure ItemChosen(Item: TMenuItem);
  end;

var
  TerminalMenu: TMenuItem;
  Chooser: TTerminalMenuChooser;

procedure TTerminalMenuChooser.ItemChosen(Item: TMenuItem);
begin
  if Assigned(Handler) then
    Handler(TTerminalCommand(Item.Tag));
end;

procedure AddCommandItem(Command: TTerminalCommand; const Text, ShortcutText: string);
var
  Item: TMenuItem;
begin
  Item := TerminalMenu.Add(Text, nil, ShortcutText);
  Item.Tag := Ord(Command);
end;

procedure BuildTerminalMenu;
begin
  TerminalMenu := TMenuItem.Create('');
  AddCommandItem(TerminalCopy, 'Copy', 'Ctrl+Shift+C');
  AddCommandItem(TerminalPaste, 'Paste', 'Ctrl+Shift+V');
  TerminalMenu.AddSeparator;
  AddCommandItem(TerminalSelectAll, 'Select All', '');
  TerminalMenu.AddSeparator;
  AddCommandItem(TerminalFont, 'Font...', '');
  AddCommandItem(TerminalTextColor, 'Text Color...', '');
  AddCommandItem(TerminalBackgroundColor, 'Background Color...', '');
  Chooser := TTerminalMenuChooser.Create;
end;

procedure ShowTerminalMenu(Control: TControl; X, Y: LongInt; Enabled: TTerminalCommands;
  Handler: TTerminalCommandEvent);
var
  Window: TControlWindow;
  Index: LongInt;
  Item: TMenuItem;
begin
  if (Control.Host = nil) or not (Control.Host.OwnerWindow is TControlWindow) then
    Exit;
  Window := TControlWindow(Control.Host.OwnerWindow);
  if TerminalMenu = nil then
    BuildTerminalMenu;
  for Index := 0 to TerminalMenu.Count - 1 do
  begin
    Item := TerminalMenu[Index];
    if not Item.IsSeparator then
      Item.Enabled := TTerminalCommand(Item.Tag) in Enabled;
  end;
  Chooser.Handler := Handler;
  ShowPopupMenu(Window, TerminalMenu, Window.ScreenLeft + Unscaled(Control.PixelBounds.Left + X),
    Window.ScreenTop + Unscaled(Control.PixelBounds.Top + Y), @Chooser.ItemChosen);
end;

function OwnerOf(Control: TControl): TWindow;
begin
  Result := nil;
  if (Control.Host <> nil) and (Control.Host.OwnerWindow is TWindow) then
    Result := TWindow(Control.Host.OwnerWindow);
end;

procedure ChooseTerminalFont(Owner: TWindow);
var
  Font: TControlFont;
  Color: TColor;
begin
  Font := TerminalControlFont;
  Color := DefaultTextColor;
  if not ChooseFontWith(Font, Color, [FontFixedPitchOnly, FontWeightOnly, FontNoScriptChoice], Owner) then
    Exit;
  RememberFont(Font.Name, Font.PointTenths);
  if Color <> ThemeColor then
    RememberColors(Color, DefaultBackgroundColor);
end;

procedure RunAppearanceCommand(Command: TTerminalCommand; Control: TControl);
var
  Color: TColor;
begin
  case Command of
    TerminalFont:
      ChooseTerminalFont(OwnerOf(Control));
    TerminalTextColor:
      begin
        Color := DefaultTextColor;
        if ChooseColorWith(Color, [ColorSolidOnly], OwnerOf(Control)) then
          RememberColors(Color, DefaultBackgroundColor);
      end;
    TerminalBackgroundColor:
      begin
        Color := DefaultBackgroundColor;
        if ChooseColorWith(Color, [ColorSolidOnly], OwnerOf(Control)) then
          RememberColors(DefaultTextColor, Color);
      end;
  end;
end;

finalization
  TerminalMenu.Free;
  Chooser.Free;
end.
