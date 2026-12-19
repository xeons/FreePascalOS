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
  The Menus page: pop-up menus with everything an item can be - a
  picture, a shortcut, a tick, a dot among choices, the default item
  in bold, a disabled item, a submenu of a submenu - opened under a
  button, as a context menu (a right click, or the menu key, on the
  panel), with a band down its side (where the theme draws one), and
  read right to left. The window's own menu bar is the menu bar; the
  status bar's context menu is a menu longer than the screen.

  It prints:

    menu TEXT             an item was chosen
    word-wrap 0|1         the ticked item
    size TEXT             the dotted choice
}
unit Gallery.MenusPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Buttons,
  Controls.Menus,
  Gallery.PageBase;

type
  TMenusPage = class(TGalleryPage)
  private
    FMenu: TMenuItem;
    FBandMenu: TMenuItem;
    FWrapItem: TMenuItem;
    FSizeItems: array[0..2] of TMenuItem;
    FMenuButton: TButton;
    FBandButton: TButton;
    procedure BuildMenus;
    procedure ItemChosen(Item: TMenuItem);
    procedure WrapChosen(Item: TMenuItem);
    procedure SizeChosen(Item: TMenuItem);
    procedure MenuOpening(Item: TMenuItem);
    procedure MenuClicked(Sender: TControl);
    procedure BandClicked(Sender: TControl);
    procedure AreaContextMenu(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
    procedure RightToLeftChanged(Sender: TControl);
    procedure ShowUnder(Button: TButton; Menu: TMenuItem);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Panels,
  Controls.Toggles,
  Gallery.Artwork;

const
  SizeNames: array[0..2] of string = ('&Small', '&Medium', '&Large');

procedure TMenusPage.Build;
var
  Area: TPanel;
  Group: TGroupBox;
begin
  BuildMenus;
  FMenuButton := AddCommand(Self, 'A pop-up &menu', PageMargin, PageMargin, 140, @MenuClicked);
  FMenuButton.Hint := 'Opens the menu under the button';
  AddToEnabled(FMenuButton);
  FBandButton := AddCommand(Self, 'With a side &band', 156, PageMargin, 140, @BandClicked);
  FBandButton.Hint := 'A band down its side, where the theme draws one (Sunrise)';
  AddToEnabled(FBandButton);
  Area := TPanel.Create(Self);
  Area.Edge := PanelSunken;
  Area.SetBounds(PageMargin, 44, 288, 120);
  Area.CanFocus := True;
  Area.OnContextMenu := @AreaContextMenu;
  AddNote(Area, 'Right-click here, or focus it (a click) and press the menu key or Shift+F10, for a ' +
    'context menu.', 8, 8, 268, 60);
  AddToEnabled(Area);
  WatchFocus(Area, 'context area');
  Group := AddSection('Properties', 304, PageMargin, 228, 100);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, '&Right to left', 10, 46, False, @RightToLeftChanged).Hint :=
    'The menus laid out for a right-to-left language';
  AddNote(Self, 'The window''s menu bar is a menu bar; F10 or Alt alone go to it. The status bar''s context ' +
    'menu has more items than fit: it scrolls.', 304, 116, 228, 80);
end;

destructor TMenusPage.Destroy;
begin
  FMenu.Free;
  FBandMenu.Free;
  inherited Destroy;
end;

procedure TMenusPage.BuildMenus;
var
  More: TMenuItem;
  Deeper: TMenuItem;
  Item: TMenuItem;
  Index: LongInt;
begin
  FMenu := TMenuItem.Create('');
  FMenu.Images := Context.Images;
  FMenu.OnOpening := @MenuOpening;
  Item := FMenu.Add('&Open', @ItemChosen, 'Ctrl+O');
  Item.IsDefault := True;
  Item := FMenu.Add('&Play', @ItemChosen);
  Item.ImageIndex := PlayPicture;
  Item := FMenu.Add('&Zoom', @ItemChosen, 'Ctrl+Plus');
  Item.ImageIndex := ZoomPicture;
  FMenu.AddSeparator;
  FWrapItem := FMenu.Add('&Word wrap', @WrapChosen);
  FWrapItem.CheckMark := MenuCheckTick;
  FMenu.AddSeparator;
  for Index := 0 to High(SizeNames) do
  begin
    FSizeItems[Index] := FMenu.Add(SizeNames[Index], @SizeChosen);
    FSizeItems[Index].CheckMark := MenuCheckDot;
    FSizeItems[Index].Tag := Index;
  end;
  FSizeItems[1].Checked := True;
  FMenu.AddSeparator;
  More := FMenu.Add('Mo&re');
  More.Add('&First', @ItemChosen);
  Deeper := More.Add('&Deeper');
  Deeper.Add('&Bottom', @ItemChosen);
  More.Add('&Second', @ItemChosen);
  Item := FMenu.Add('&Disabled', @ItemChosen);
  Item.Enabled := False;
  FBandMenu := TMenuItem.Create('');
  FBandMenu.SideBand := 'Gallery';
  FBandMenu.Images := Context.Images;
  for Index := 1 to 6 do
    FBandMenu.Add('Item &' + IntToStr(Index), @ItemChosen).ImageIndex := Index mod 4;
end;

procedure TMenusPage.ItemChosen(Item: TMenuItem);
begin
  Log('menu ' + Item.Caption);
end;

procedure TMenusPage.WrapChosen(Item: TMenuItem);
begin
  Item.Checked := not Item.Checked;
  Log('word-wrap ' + IntToStr(Ord(Item.Checked)));
end;

procedure TMenusPage.SizeChosen(Item: TMenuItem);
var
  Index: LongInt;
begin
  for Index := 0 to High(FSizeItems) do
    FSizeItems[Index].Checked := FSizeItems[Index] = Item;
  Log('size ' + Item.Caption);
end;

procedure TMenusPage.MenuOpening(Item: TMenuItem);
begin
  Log('menu-opening');
end;

{ Below Button: its place on the screen, logical units. }
procedure TMenusPage.ShowUnder(Button: TButton; Menu: TMenuItem);
var
  Box: TRectangle;
begin
  Box := Button.PixelBounds;
  Box := MakeRectangle(Context.Window.ScreenLeft + Unscaled(Box.Left), Context.Window.ScreenTop + Unscaled(Box.Top),
    Unscaled(RectangleWidth(Box)), Unscaled(RectangleHeight(Box)));
  ShowPopupMenuFromBox(Context.Window, Menu, Box);
end;

procedure TMenusPage.MenuClicked(Sender: TControl);
begin
  ShowUnder(FMenuButton, FMenu);
end;

procedure TMenusPage.BandClicked(Sender: TControl);
begin
  ShowUnder(FBandButton, FBandMenu);
end;

procedure TMenusPage.AreaContextMenu(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
begin
  Log('context-menu ' + IntToStr(Ord(FromKeyboard)));
  ShowPopupMenu(Context.Window, FMenu, Context.Window.ScreenLeft + Unscaled(Sender.PixelBounds.Left + X),
    Context.Window.ScreenTop + Unscaled(Sender.PixelBounds.Top + Y));
end;

procedure TMenusPage.RightToLeftChanged(Sender: TControl);
begin
  FMenu.RightToLeft := TCheckBox(Sender).Checked;
  FBandMenu.RightToLeft := FMenu.RightToLeft;
end;

end.
