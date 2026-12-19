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
  The Child windows page: an MDI area - child windows inside the page,
  each with a title bar, buttons to minimize, maximize and close, and
  borders to drag - with buttons that add one, tile them side by side
  or one under another, cascade them and line the minimized ones up.
  Ctrl+F6 goes from one to the next. The last child asks before it
  closes.

  It prints:

    child-active TEXT     the active child changed
    child-closed TEXT     a child was closed
}
unit Gallery.ChildWindowsPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.MdiArea,
  Gallery.PageBase;

type
  TChildWindowsPage = class(TGalleryPage)
  private
    FArea: TMdiArea;
    FMade: LongInt;
    procedure AddChildWindow;
    procedure ActiveChanged(Sender: TControl);
    procedure CloseRequested(Sender: TControl; var CanClose: Boolean);
    procedure AddClicked(Sender: TControl);
    procedure TileAcrossClicked(Sender: TControl);
    procedure TileDownClicked(Sender: TControl);
    procedure CascadeClicked(Sender: TControl);
    procedure ArrangeClicked(Sender: TControl);
  protected
    procedure Build; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Panels,
  Controls.Dialogs,
  Controls.MessageBoxes;

procedure TChildWindowsPage.Build;
var
  Bar: TPanel;
  Left: LongInt;

  procedure AddBarButton(const Caption: string; Width: LongInt; Handler: TControlEvent);
  begin
    AddToEnabled(AddCommand(Bar, Caption, Left, 4, Width, Handler));
    Inc(Left, Width + 6);
  end;

begin
  AutoScroll := False;
  Bar := TPanel.Create(Self);
  Bar.SetBounds(0, 0, 0, 32);
  Bar.Align := AlignTop;
  Left := PageMargin;
  AddBarButton('&New window', 96, @AddClicked);
  AddBarButton('Tile &across', 90, @TileAcrossClicked);
  AddBarButton('Tile &down', 84, @TileDownClicked);
  AddBarButton('&Cascade', 76, @CascadeClicked);
  AddBarButton('Line &up icons', 100, @ArrangeClicked);
  FArea := TMdiArea.Create(Self);
  FArea.Align := AlignClient;
  FArea.OnActiveChildChanged := @ActiveChanged;
  FArea.Hint := '';
  AddToEnabled(FArea);
  AddChildWindow;
  AddChildWindow;
  AddChildWindow;
end;

procedure TChildWindowsPage.AddChildWindow;
var
  Child: TMdiChild;
  Offset: LongInt;
begin
  Inc(FMade);
  Offset := Scaled(24 * ((FMade - 1) mod 5));
  Child := FArea.AddChild('Document ' + IntToStr(FMade),
    MakeRectangle(Scaled(8) + Offset, Scaled(8) + Offset, Scaled(220), Scaled(120)));
  Child.OnCloseRequested := @CloseRequested;
  AddNote(Child, 'A child window inside the page. Drag its title or its borders.', 4, 4, 190, 48);
end;

procedure TChildWindowsPage.ActiveChanged(Sender: TControl);
begin
  if FArea.ActiveChild <> nil then
    Log('child-active ' + FArea.ActiveChild.Text);
end;

procedure TChildWindowsPage.CloseRequested(Sender: TControl; var CanClose: Boolean);
begin
  if FArea.MdiChildCount = 1 then
    CanClose := ShowMessageBox('Close', 'Close the last child window?', MessageYesNo, SignQuestion,
      Context.Window) = ResultYes;
  if CanClose then
    Log('child-closed ' + Sender.Text);
end;

procedure TChildWindowsPage.AddClicked(Sender: TControl);
begin
  AddChildWindow;
end;

procedure TChildWindowsPage.TileAcrossClicked(Sender: TControl);
begin
  FArea.Tile(True);
end;

procedure TChildWindowsPage.TileDownClicked(Sender: TControl);
begin
  FArea.Tile(False);
end;

procedure TChildWindowsPage.CascadeClicked(Sender: TControl);
begin
  FArea.Cascade;
end;

procedure TChildWindowsPage.ArrangeClicked(Sender: TControl);
begin
  FArea.ArrangeIcons;
end;

end.
