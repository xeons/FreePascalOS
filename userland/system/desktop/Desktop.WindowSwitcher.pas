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
  The window switcher (Alt+Tab): the windows of the virtual desktop
  shown, the one used last first, as thumbnails in rows in the middle of
  the first display, the chosen one framed and its title below. Each
  Tab while Alt is held chooses the next (Shift+Tab, the arrows: the
  one before or beside); letting Alt go activates it, Escape leaves
  everything as it was, a click on a thumbnail activates that one. It
  opens on the window used before the active one, so Alt+Tab alone goes
  back and forth between two windows.

  It never takes the keyboard: the shell holds it (the display server's
  HotkeyHoldsKeyboard) and passes the keys on (Step, Choose, Cancel).
  It says "switcher N" when it opens, "switcher-at TITLE" as the choice
  moves and "switcher-chose TITLE".
}
unit Desktop.WindowSwitcher;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Image.Model,
  Controls.Base,
  Controls.Window,
  Desktop.WindowList;

type
  TSwitcherEvent = procedure of object;

  TWindowSwitcher = class(TControlWindow)
  private
    FIds: TLongWordArray;
    FTitles: array of string;
    FPictures: array of TImage;
    FChosen: LongInt;
    FColumns: LongInt;
    FOnClosed: TSwitcherEvent;
    function CellBounds(Index: LongInt): TRectangle;
    procedure PaintCells(Sender: TControl; var Canvas: TCanvas);
    procedure Finish(Chosen: Boolean);
  protected
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure CloseRequested; override;
  public
    { The windows Ids (the one used last first) of WindowList; Back: the
      choice starts at the last instead of the second. }
    constructor CreateSwitcher(WindowList: TWindowList; const Ids: TLongWordArray; Back: Boolean);
    destructor Destroy; override;
    procedure Open;
    { The choice moves Step windows on (negative: back); Rows: by rows. }
    procedure Step(Count: LongInt; Rows: Boolean = False);
    { Activates the window chosen, or none (Cancel); it is to be freed
      (OnClosed). }
    procedure Choose;
    procedure Cancel;
    property OnClosed: TSwitcherEvent read FOnClosed write FOnClosed;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Bevels,
  Image.Surfaces,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Shell,
  Windowing.Displays,
  Windowing.WindowIcons,
  Windowing.WindowThumbnails,
  Controls.Text,
  Controls.WindowIcons,
  Desktop.TaskIcons,
  Desktop.SmallPictures,
  Desktop.Report;

const
  { Logical units. }
  PictureWidth = 160;
  PictureHeight = 100;
  CellPadding = 8;
  TitleHeight = 24;
  MostColumns = 6;
  Padding = 12;

constructor TWindowSwitcher.CreateSwitcher(WindowList: TWindowList; const Ids: TLongWordArray; Back: Boolean);
var
  Index: LongInt;
  Place: LongInt;
  Rows: LongInt;
  Width: LongInt;
  Height: LongInt;
  Display: TDisplayInformation;
begin
  FIds := Copy(Ids);
  SetLength(FTitles, Length(FIds));
  SetLength(FPictures, Length(FIds));
  for Index := 0 to High(FIds) do
  begin
    Place := WindowList.IndexOf(FIds[Index]);
    if Place >= 0 then
      FTitles[Index] := WindowList[Place].Title;
    FPictures[Index] := nil;
  end;
  FColumns := Length(FIds);
  if FColumns > MostColumns then
    FColumns := MostColumns;
  if FColumns < 1 then
    FColumns := 1;
  Rows := (Length(FIds) + FColumns - 1) div FColumns;
  if Rows < 1 then
    Rows := 1;
  Width := 2 * Padding + FColumns * (PictureWidth + 2 * CellPadding);
  Height := 2 * Padding + Rows * (PictureHeight + 2 * CellPadding) + TitleHeight;
  if not DescribeDisplay(0, Display) then
  begin
    Display.Left := 0;
    Display.Top := 0;
    Display.LogicalWidth := Width;
    Display.LogicalHeight := Height;
  end;
  inherited Create('Switch windows', Display.Left + (Display.LogicalWidth - Width) div 2,
    Display.Top + (Display.LogicalHeight - Height) div 2, Width, Height, WindowTopmost or WindowNoActivate);
  Root.OnPaint := @PaintCells;
  FChosen := 0;
  if Length(FIds) > 1 then
  begin
    if Back then
      FChosen := High(FIds)
    else
      FChosen := 1;
  end;
end;

destructor TWindowSwitcher.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPictures) do
    FPictures[Index].Free;
  inherited Destroy;
end;

function TWindowSwitcher.CellBounds(Index: LongInt): TRectangle;
var
  CellWidth: LongInt;
  CellHeight: LongInt;
begin
  CellWidth := Scaled(PictureWidth + 2 * CellPadding);
  CellHeight := Scaled(PictureHeight + 2 * CellPadding);
  Result := MakeRectangle(Scaled(Padding) + (Index mod FColumns) * CellWidth, Scaled(Padding) +
    (Index div FColumns) * CellHeight, CellWidth, CellHeight);
end;

procedure TWindowSwitcher.Open;
var
  Index: LongInt;
  Picture: TIconPicture;
  Cell: TRectangle;
begin
  PrepareToReceive;
  for Index := 0 to High(FIds) do
    if DescribeWindowThumbnail(FIds[Index], Scaled(PictureWidth), Scaled(PictureHeight), Picture) then
      FPictures[Index] := ImageOfIconPicture(Picture);
  Show;
  Say('switcher ' + IntToStr(Length(FIds)));
  for Index := 0 to High(FIds) do
  begin
    Cell := CellBounds(Index);
    SayPlace('switcher-' + FTitles[Index], Self, (Cell.Left + Cell.Right) div 2, (Cell.Top + Cell.Bottom) div 2);
  end;
  if Length(FIds) > 0 then
    Say('switcher-at ' + FTitles[FChosen]);
end;

procedure TWindowSwitcher.PaintCells(Sender: TControl; var Canvas: TCanvas);
var
  Index: LongInt;
  Cell: TRectangle;
  Box: TRectangle;
  Icon: TRectangle;
  Side: LongInt;
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), Theme.Menu);
  DrawBevel(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), RaisedThemeBevel);
  Side := Scaled(32);
  for Index := 0 to High(FIds) do
  begin
    Cell := CellBounds(Index);
    if Index = FChosen then
    begin
      FillRectangle(Canvas, Cell, MixColors(Theme.Menu, Theme.MenuSelection, 64));
      DrawRectangleOutline(Canvas, Cell, Theme.MenuSelection);
      DrawRectangleOutline(Canvas, InflateRectangle(Cell, -1), Theme.MenuSelection);
    end;
    Box := InflateRectangle(Cell, -Scaled(CellPadding));
    if FPictures[Index] <> nil then
    begin
      Box := MakeRectangle(Box.Left + (RectangleWidth(Box) - FPictures[Index].Width) div 2,
        Box.Top + (RectangleHeight(Box) - FPictures[Index].Height) div 2, FPictures[Index].Width,
        FPictures[Index].Height);
      DrawSurface(Canvas, ImageSurface(FPictures[Index]), MakeRectangle(0, 0, FPictures[Index].Width,
        FPictures[Index].Height), Box.Left, Box.Top, False, AlphaOpaque);
      DrawRectangleOutline(Canvas, InflateRectangle(Box, 1), Theme.Shadow);
    end;
    { The window's icon over the bottom left of its picture. }
    Icon := MakeRectangle(Cell.Left + Scaled(CellPadding), Cell.Bottom - Scaled(CellPadding) - Side, Side, Side);
    if not DrawTaskIcon(Canvas, FIds[Index], Icon) then
      DrawTaskWindowMark(Canvas, Icon);
  end;
  if Length(FIds) > 0 then
    DrawTextInBox(Canvas, ControlBoldFace, FTitles[FChosen], MakeRectangle(Scaled(Padding), PixelHeight -
      Scaled(Padding + TitleHeight), PixelWidth - 2 * Scaled(Padding), Scaled(TitleHeight)), AlignTextCenter,
      Theme.MenuText)
  else
    DrawTextInBox(Canvas, ControlFace, 'No windows', MakeRectangle(0, 0, PixelWidth, PixelHeight), AlignTextCenter,
      Theme.MenuText);
end;

procedure TWindowSwitcher.Step(Count: LongInt; Rows: Boolean);
var
  Total: LongInt;
begin
  Total := Length(FIds);
  if Total = 0 then
    Exit;
  if Rows then
    Count := Count * FColumns;
  FChosen := ((FChosen + Count) mod Total + Total) mod Total;
  Say('switcher-at ' + FTitles[FChosen]);
  Invalidate;
end;

procedure TWindowSwitcher.Finish(Chosen: Boolean);
begin
  Hide;
  if Chosen and (Length(FIds) > 0) then
  begin
    Say('switcher-chose ' + FTitles[FChosen]);
    ManageWindow(FIds[FChosen], ManageActivate);
  end
  else
    Say('switcher-cancelled');
  if Assigned(FOnClosed) then
    FOnClosed();
end;

procedure TWindowSwitcher.Choose;
begin
  Finish(True);
end;

procedure TWindowSwitcher.Cancel;
begin
  Finish(False);
end;

procedure TWindowSwitcher.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
begin
  inherited PointerUp(X, Y, Button);
  for Index := 0 to High(FIds) do
    if RectangleContainsPoint(CellBounds(Index), X, Y) then
    begin
      FChosen := Index;
      Choose;
      Exit;
    end;
end;

procedure TWindowSwitcher.CloseRequested;
begin
  Cancel;
end;

end.
