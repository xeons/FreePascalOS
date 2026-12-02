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
  The overview (Super+Tab, or the desktop switcher's menu): the windows
  of the virtual desktop shown as thumbnails with their titles over the
  work area of the first display, and along the bottom a tile for each
  desktop (its name, its windows' icons, the one shown framed) and one
  to add a desktop.

  A click on a thumbnail activates its window and closes the overview,
  its close button asks the window to close; a thumbnail dragged onto a
  desktop's tile moves the window there. A click on a tile shows that
  desktop (the overview stays, with its windows), the close button of a
  tile takes the desktop away (its windows join the one before), the
  last tile adds one. The arrow keys choose a thumbnail, Enter
  activates it, Escape (or Super+Tab again) closes the overview.

  It is the shell's own window, above the others, which takes the
  keyboard while open. It says "task-view N" when it opens (N windows)
  and as its windows change, "place view-TITLE X Y", "place
  view-close-TITLE X Y", "place view-desktop-N X Y" (from 1), "place
  view-desktop-close-N X Y", "place view-desktop-add X Y", and
  "view-moved TITLE N" when a window is dragged to desktop N.

  In the outlined look the windows are rounded cards centred over a
  darkened wallpaper, the chosen one outlined in the accent, and the
  desktops' tiles are rounded with the shown one in the accent.
}
unit Desktop.TaskView;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Image.Model,
  Controls.Base,
  Controls.Window,
  Desktop.WindowList,
  Desktop.VirtualDesktops;

type
  TTaskViewEvent = procedure of object;

  TTaskView = class(TControlWindow)
  private
    FWindowList: TWindowList;
    FDesktops: TVirtualDesktops;
    FIds: TLongWordArray;
    FTitles: array of string;
    FPictures: array of TImage;
    FChosen: LongInt;
    FHot: LongInt;
    FPressed: LongInt;
    FDragging: Boolean;
    FPressX: LongInt;
    FPressY: LongInt;
    FDragX: LongInt;
    FDragY: LongInt;
    FClosing: Boolean;
    FOnClosed: TTaskViewEvent;
    function Columns: LongInt;
    function CellBounds(Index: LongInt): TRectangle;
    function CloseBox(Index: LongInt): TRectangle;
    function StripTop: LongInt;
    function TileBounds(Index: LongInt): TRectangle;
    function TileCloseBox(Index: LongInt): TRectangle;
    function CellAt(X, Y: LongInt): LongInt;
    function TileAt(X, Y: LongInt): LongInt;
    procedure ClearPictures;
    procedure PaintView(Sender: TControl; var Canvas: TCanvas);
    procedure PaintTiles(var Canvas: TCanvas);
    procedure TellPlaces;
  protected
    procedure KeyDown(Code, Character, Modifiers: LongWord); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure ActiveChanged; override;
    procedure CloseRequested; override;
  public
    { Over Area (the first display's work area, logical units). }
    constructor CreateTaskView(WindowList: TWindowList; Desktops: TVirtualDesktops; const Area: TRectangle);
    destructor Destroy; override;
    { Shows it, with the windows of the desktop shown. }
    procedure Open;
    { The windows or the desktops changed: shown again. }
    procedure Refresh;
    { Hides it (OnClosed). }
    procedure Close;
    { It closed (activating a window, or not); it is to be freed. }
    property OnClosed: TTaskViewEvent read FOnClosed write FOnClosed;
    property Closing: Boolean read FClosing;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Bevels,
  Image.Surfaces,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Shell,
  Windowing.WindowIcons,
  Windowing.WindowThumbnails,
  Controls.Text,
  Controls.Keys,
  Controls.IconTheme,
  Controls.WindowIcons,
  Controls.OutlinedParts,
  Desktop.FlyoutPainting,
  Desktop.TaskIcons,
  Desktop.SmallPictures,
  Desktop.Report;

const
  { Logical units. }
  PictureWidth = 240;
  PictureHeight = 150;
  TitleHeight = 24;
  CellPadding = 12;
  StripHeight = 120;
  TileWidth = 150;
  TileHeight = 90;
  TileGap = 16;
  CloseSize = 20;
  DragDistance = 8;

constructor TTaskView.CreateTaskView(WindowList: TWindowList; Desktops: TVirtualDesktops; const Area: TRectangle);
begin
  FWindowList := WindowList;
  FDesktops := Desktops;
  FChosen := 0;
  FHot := -1;
  FPressed := -1;
  inherited Create('Task view', Area.Left, Area.Top, RectangleWidth(Area), RectangleHeight(Area), WindowTopmost);
  Root.OnPaint := @PaintView;
end;

destructor TTaskView.Destroy;
begin
  ClearPictures;
  inherited Destroy;
end;

procedure TTaskView.ClearPictures;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPictures) do
    FPictures[Index].Free;
  FPictures := nil;
end;

function TTaskView.Columns: LongInt;
begin
  Result := (PixelWidth - Scaled(CellPadding)) div Scaled(PictureWidth + 2 * CellPadding);
  if Result < 1 then
    Result := 1;
end;

function TTaskView.CellBounds(Index: LongInt): TRectangle;
var
  CellWidth: LongInt;
  CellHeight: LongInt;
  Count: LongInt;
  InRow: LongInt;
  Left: LongInt;
  Top: LongInt;
  Rows: LongInt;
begin
  CellWidth := Scaled(PictureWidth + 2 * CellPadding);
  CellHeight := Scaled(PictureHeight + TitleHeight + 2 * CellPadding);
  Count := Length(FIds);
  InRow := Columns;
  if Count - (Index div Columns) * Columns < InRow then
    InRow := Count - (Index div Columns) * Columns;
  { Each row centred; in the outlined look the rows too, above the
    desktops' strip. }
  Left := (PixelWidth - InRow * CellWidth) div 2;
  Top := Scaled(CellPadding);
  if Theme.OutlinedLook then
  begin
    Rows := (Count + Columns - 1) div Columns;
    if (StripTop - Rows * CellHeight) div 2 > Top then
      Top := (StripTop - Rows * CellHeight) div 2;
  end;
  Result := MakeRectangle(Left + (Index mod Columns) * CellWidth, Top + (Index div Columns) * CellHeight, CellWidth,
    CellHeight);
end;

function TTaskView.CloseBox(Index: LongInt): TRectangle;
var
  Cell: TRectangle;
begin
  Cell := CellBounds(Index);
  Result := MakeRectangle(Cell.Right - Scaled(CellPadding + CloseSize), Cell.Top + Scaled(CellPadding),
    Scaled(CloseSize), Scaled(CloseSize));
end;

function TTaskView.StripTop: LongInt;
begin
  Result := PixelHeight - Scaled(StripHeight);
end;

{ The desktops' tiles and, last, the one that adds a desktop. }
function TTaskView.TileBounds(Index: LongInt): TRectangle;
var
  Count: LongInt;
  Left: LongInt;
  Step: LongInt;
begin
  Count := FDesktops.Count + 1;
  Step := Scaled(TileWidth + TileGap);
  Left := (PixelWidth - Count * Step + Scaled(TileGap)) div 2;
  Result := MakeRectangle(Left + Index * Step, StripTop + (Scaled(StripHeight) - Scaled(TileHeight)) div 2,
    Scaled(TileWidth), Scaled(TileHeight));
end;

function TTaskView.TileCloseBox(Index: LongInt): TRectangle;
var
  Tile: TRectangle;
begin
  Tile := TileBounds(Index);
  Result := MakeRectangle(Tile.Right - Scaled(CloseSize) - Scaled(2), Tile.Top + Scaled(2), Scaled(CloseSize),
    Scaled(CloseSize));
end;

function TTaskView.CellAt(X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FIds) do
    if RectangleContainsPoint(CellBounds(Index), X, Y) then
      Exit(Index);
  Result := -1;
end;

function TTaskView.TileAt(X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to FDesktops.Count do
    if RectangleContainsPoint(TileBounds(Index), X, Y) then
      Exit(Index);
  Result := -1;
end;

procedure TTaskView.Refresh;
var
  Ordered: TLongWordArray;
  Index: LongInt;
  Place: LongInt;
  Entry: TTaskWindow;
  Picture: TIconPicture;
begin
  if FClosing then
    Exit;
  ClearPictures;
  FIds := nil;
  FTitles := nil;
  Ordered := FWindowList.WindowsByActivation;
  for Index := 0 to High(Ordered) do
  begin
    Place := FWindowList.IndexOf(Ordered[Index]);
    if Place < 0 then
      Continue;
    Entry := FWindowList[Place];
    if ((Entry.Flags and ShellWindowAllDesktops) = 0) and (Entry.Desktop <> FDesktops.Current) then
      Continue;
    Insert(Entry.Id, FIds, Length(FIds));
    Insert(Entry.Title, FTitles, Length(FTitles));
  end;
  SetLength(FPictures, Length(FIds));
  PrepareToReceive;
  for Index := 0 to High(FIds) do
  begin
    FPictures[Index] := nil;
    if DescribeWindowThumbnail(FIds[Index], Scaled(PictureWidth), Scaled(PictureHeight), Picture) then
      FPictures[Index] := ImageOfIconPicture(Picture);
  end;
  if FChosen > High(FIds) then
    FChosen := High(FIds);
  if FChosen < 0 then
    FChosen := 0;
  Invalidate;
  Say('task-view ' + IntToStr(Length(FIds)));
  TellPlaces;
end;

procedure TTaskView.Open;
begin
  Refresh;
  Show;
  Activate;
end;

procedure TTaskView.TellPlaces;
var
  Index: LongInt;
  Box: TRectangle;
begin
  for Index := 0 to High(FIds) do
  begin
    Box := CellBounds(Index);
    SayPlace('view-' + FTitles[Index], Self, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2);
    Box := CloseBox(Index);
    SayPlace('view-close-' + FTitles[Index], Self, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2);
  end;
  for Index := 0 to FDesktops.Count do
  begin
    Box := TileBounds(Index);
    if Index = FDesktops.Count then
      SayPlace('view-desktop-add', Self, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2)
    else
    begin
      SayPlace('view-desktop-' + IntToStr(Index + 1), Self, (Box.Left + Box.Right) div 2,
        (Box.Top + Box.Bottom) div 2);
      Box := TileCloseBox(Index);
      SayPlace('view-desktop-close-' + IntToStr(Index + 1), Self, (Box.Left + Box.Right) div 2,
        (Box.Top + Box.Bottom) div 2);
    end;
  end;
end;

procedure DrawCloseGlyph(var Canvas: TCanvas; const Box: TRectangle; Hot: Boolean);
begin
  PaintCloseFace(Canvas, Box, Hot);
  if not DrawThemeIcon(Canvas, 'action-close', InflateRectangle(Box, -Scaled(3))) then
    DrawRectangleOutline(Canvas, Box, Theme.FaceText);
end;

procedure PaintAddTile(var Canvas: TCanvas; const Tile: TRectangle);
begin
  if Theme.OutlinedLook then
  begin
    DrawOutlinedButtonRadius(Canvas, Tile, PartStateNormal, EmphasisPlain, Scaled(Theme.WindowRadius));
    DrawTextInBox(Canvas, ControlBoldFace, '+  New desktop', Tile, AlignTextCenter, Theme.FaceText);
    Exit;
  end;
  FillRectangle(Canvas, Tile, Theme.Field);
  DrawBevel(Canvas, Tile, RaisedThemeBevel);
  DrawTextInBox(Canvas, ControlBoldFace, '+  New desktop', Tile, AlignTextCenter, Theme.FieldText);
end;

{ A desktop's tile: a little of the wallpaper, the shown one framed. }
procedure PaintDesktopTile(var Canvas: TCanvas; const Tile: TRectangle; Shown: Boolean);
var
  Radius: LongInt;
begin
  if Theme.OutlinedLook then
  begin
    Radius := Scaled(Theme.WindowRadius);
    FillRoundedGradient(Canvas, InflateRectangle(Tile, -1), Radius - 1, Theme.WallpaperTop, Theme.WallpaperBottom);
    if Shown then
    begin
      DrawRoundedOutline(Canvas, Tile, Radius, 2 * OutlineWidth, Theme.Accent);
      DrawFocusRing(Canvas, Tile, Radius);
    end
    else
      DrawRoundedOutline(Canvas, Tile, Radius, OutlineWidth, Theme.Outline);
    Exit;
  end;
  FillRectangle(Canvas, Tile, Theme.Desktop);
  if Shown then
  begin
    DrawRectangleOutline(Canvas, InflateRectangle(Tile, Scaled(2)), Theme.Selection);
    DrawRectangleOutline(Canvas, InflateRectangle(Tile, Scaled(3)), Theme.Selection);
  end
  else
    DrawRectangleOutline(Canvas, Tile, Theme.Shadow);
end;

{ A window's cell: in the outlined look always a rounded card (outlined
  in the accent when chosen or under the pointer); otherwise only the
  chosen one and the one under the pointer are lit. }
procedure PaintWindowCell(var Canvas: TCanvas; const Cell: TRectangle; Chosen, Hot: Boolean);
var
  Radius: LongInt;
  Card: TRectangle;
begin
  if not Theme.OutlinedLook then
  begin
    if Chosen or Hot then
    begin
      FillRectangle(Canvas, Cell, MixColors(Theme.Menu, Theme.MenuSelection, 64));
      DrawRectangleOutline(Canvas, Cell, Theme.MenuSelection);
    end;
    Exit;
  end;
  Radius := Scaled(Theme.WindowRadius);
  { A gap between neighbouring cards. }
  Card := InflateRectangle(Cell, -Scaled(CellPadding) div 3);
  if Chosen then
  begin
    DrawOutlinedBox(Canvas, Card, Radius, Theme.Menu, Theme.Accent);
    DrawRoundedOutline(Canvas, Card, Radius, 2 * OutlineWidth, Theme.Accent);
  end
  else if Hot then
    DrawOutlinedBox(Canvas, Card, Radius, Theme.Menu, MixColors(Theme.Outline, Theme.Accent, 160))
  else
    DrawOutlinedBox(Canvas, Card, Radius, Theme.Menu, Theme.Outline);
end;

{ The text colour over a cell: on the cards, the menu's; otherwise the
  desktop's, straight on the darkened backdrop. }
function CellTextColor: TColor;
begin
  if Theme.OutlinedLook then
    Result := Theme.MenuText
  else
    Result := Theme.DesktopIconText;
end;

procedure TTaskView.PaintTiles(var Canvas: TCanvas);
var
  Index: LongInt;
  Tile: TRectangle;
  Place: LongInt;
  Entry: TTaskWindow;
  Icon: TRectangle;
  Icons: LongInt;
  Side: LongInt;
begin
  FillRectangle(Canvas, MakeRectangle(0, StripTop, PixelWidth, Scaled(StripHeight)), Theme.Face);
  if Theme.OutlinedLook then
    DrawSeparatorHorizontal(Canvas, 0, PixelWidth, StripTop)
  else
    FillRectangle(Canvas, MakeRectangle(0, StripTop, PixelWidth, 1), Theme.Shadow);
  Side := Scaled(16);
  for Index := 0 to FDesktops.Count do
  begin
    Tile := TileBounds(Index);
    if Index = FDesktops.Count then
    begin
      PaintAddTile(Canvas, Tile);
      Continue;
    end;
    PaintDesktopTile(Canvas, Tile, Index = FDesktops.Current);
    { Its windows' icons in a row. }
    Icons := 0;
    for Place := 0 to FWindowList.Count - 1 do
    begin
      Entry := FWindowList[Place];
      if not FWindowList.HasButton(Place) or ((Entry.Flags and ShellWindowAllDesktops) <> 0) or
         (Entry.Desktop <> Index) then
        Continue;
      Icon := MakeRectangle(Tile.Left + Scaled(6) + Icons * (Side + Scaled(4)), Tile.Top + Scaled(6), Side, Side);
      if Icon.Right > Tile.Right - Scaled(CloseSize) then
        Break;
      if not DrawTaskIcon(Canvas, Entry.Id, Icon) then
        DrawTaskWindowMark(Canvas, Icon);
      Inc(Icons);
    end;
    DrawTextInBox(Canvas, ControlBoldFace, FDesktops.Name(Index), MakeRectangle(Tile.Left, Tile.Bottom -
      Scaled(TitleHeight), RectangleWidth(Tile), Scaled(TitleHeight)), AlignTextCenter, Theme.DesktopIconText);
    if FDesktops.Count > 1 then
      DrawCloseGlyph(Canvas, TileCloseBox(Index), False);
  end;
end;

procedure TTaskView.PaintView(Sender: TControl; var Canvas: TCanvas);
var
  Index: LongInt;
  Cell: TRectangle;
  Box: TRectangle;
  Icon: TRectangle;
  Side: LongInt;
begin
  if Theme.OutlinedLook then
    FillVerticalGradient(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), MixColors(Theme.WallpaperTop,
      ColorBlack, 110), MixColors(Theme.WallpaperBottom, ColorBlack, 110))
  else
    FillRectangle(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), MixColors(Theme.Desktop, Theme.DarkShadow,
      128));
  Side := Scaled(16);
  for Index := 0 to High(FIds) do
  begin
    Cell := CellBounds(Index);
    PaintWindowCell(Canvas, Cell, Index = FChosen, Index = FHot);
    Icon := MakeRectangle(Cell.Left + Scaled(CellPadding), Cell.Top + Scaled(CellPadding) + (Scaled(TitleHeight) -
      Side) div 2, Side, Side);
    if not DrawTaskIcon(Canvas, FIds[Index], Icon) then
      DrawTaskWindowMark(Canvas, Icon);
    DrawTextInBox(Canvas, ControlFace, FTitles[Index], MakeRectangle(Icon.Right + Scaled(6), Cell.Top +
      Scaled(CellPadding), RectangleWidth(Cell) - 2 * Scaled(CellPadding) - Side - Scaled(CloseSize + 8),
      Scaled(TitleHeight)), AlignTextLeft, CellTextColor);
    if Index = FHot then
      DrawCloseGlyph(Canvas, CloseBox(Index), False);
    if (FPictures[Index] <> nil) and not (FDragging and (Index = FPressed)) then
    begin
      Box := MakeRectangle(Cell.Left + (RectangleWidth(Cell) - FPictures[Index].Width) div 2,
        Cell.Top + Scaled(CellPadding + TitleHeight) + (Scaled(PictureHeight) - FPictures[Index].Height) div 2,
        FPictures[Index].Width, FPictures[Index].Height);
      DrawSurface(Canvas, ImageSurface(FPictures[Index]), MakeRectangle(0, 0, FPictures[Index].Width,
        FPictures[Index].Height), Box.Left, Box.Top, False, AlphaOpaque);
      if Theme.OutlinedLook then
        DrawPictureFrame(Canvas, InflateRectangle(Box, 1));
    end;
  end;
  if Length(FIds) = 0 then
    DrawTextInBox(Canvas, ControlFace, 'No windows on ' + FDesktops.Name(FDesktops.Current), MakeRectangle(0, 0,
      PixelWidth, StripTop), AlignTextCenter, Theme.DesktopIconText);
  PaintTiles(Canvas);
  { The thumbnail dragged, under the pointer. }
  if FDragging and (FPressed >= 0) and (FPressed <= High(FPictures)) and (FPictures[FPressed] <> nil) then
    DrawSurface(Canvas, ImageSurface(FPictures[FPressed]), MakeRectangle(0, 0, FPictures[FPressed].Width,
      FPictures[FPressed].Height), FDragX - FPictures[FPressed].Width div 2, FDragY - FPictures[FPressed].Height div 2,
      False, 192);
end;

procedure TTaskView.Close;
begin
  if FClosing then
    Exit;
  FClosing := True;
  Hide;
  Say('task-view-closed');
  if Assigned(FOnClosed) then
    FOnClosed();
end;

procedure TTaskView.KeyDown(Code, Character, Modifiers: LongWord);
var
  Count: LongInt;
begin
  Count := Length(FIds);
  case Code of
    KeyEscape:
      Close;
    KeyEnter, KeySpace:
      if Count > 0 then
      begin
        ManageWindow(FIds[FChosen], ManageActivate);
        Close;
      end;
    KeyArrowLeft, KeyArrowRight, KeyArrowUp, KeyArrowDown:
      if Count > 0 then
      begin
        case Code of
          KeyArrowLeft:
            FChosen := FChosen - 1;
          KeyArrowRight:
            FChosen := FChosen + 1;
          KeyArrowUp:
            FChosen := FChosen - Columns;
        else
          FChosen := FChosen + Columns;
        end;
        FChosen := (FChosen mod Count + Count) mod Count;
        Invalidate;
      end;
  else
    inherited KeyDown(Code, Character, Modifiers);
  end;
end;

procedure TTaskView.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  inherited PointerDown(X, Y, Button);
  if Button <> ButtonLeft then
    Exit;
  FPressed := CellAt(X, Y);
  FPressX := X;
  FPressY := Y;
  FDragging := False;
end;

procedure TTaskView.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Hot: LongInt;
begin
  inherited PointerMove(X, Y, Buttons);
  if (FPressed >= 0) and ((Buttons and (1 shl ButtonLeft)) <> 0) then
  begin
    if not FDragging and ((Abs(X - FPressX) > Scaled(DragDistance)) or (Abs(Y - FPressY) > Scaled(DragDistance))) then
      FDragging := True;
    if FDragging then
    begin
      FDragX := X;
      FDragY := Y;
      Invalidate;
      Exit;
    end;
  end;
  Hot := CellAt(X, Y);
  if Hot <> FHot then
  begin
    FHot := Hot;
    Invalidate;
  end;
end;

procedure TTaskView.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Cell: LongInt;
  Tile: LongInt;
  Pressed: LongInt;
  WasDragging: Boolean;
begin
  inherited PointerUp(X, Y, Button);
  if Button <> ButtonLeft then
    Exit;
  Pressed := FPressed;
  WasDragging := FDragging;
  FPressed := -1;
  FDragging := False;
  Tile := TileAt(X, Y);
  if WasDragging then
  begin
    Invalidate;
    if (Pressed >= 0) and (Pressed <= High(FIds)) and (Tile >= 0) then
    begin
      if Tile = FDesktops.Count then
      begin
        FDesktops.Add(False);
        Say(Format('view-moved %s %d', [FTitles[Pressed], Tile + 1]));
        ManageWindowWith(FIds[Pressed], ManageMoveToDesktop, Tile);
      end
      else if Tile <> FDesktops.Current then
      begin
        Say(Format('view-moved %s %d', [FTitles[Pressed], Tile + 1]));
        ManageWindowWith(FIds[Pressed], ManageMoveToDesktop, Tile);
      end;
    end;
    Exit;
  end;
  if Tile >= 0 then
  begin
    if Tile = FDesktops.Count then
      FDesktops.Add(True)
    else if (FDesktops.Count > 1) and RectangleContainsPoint(TileCloseBox(Tile), X, Y) then
      FDesktops.Remove(Tile)
    else
      FDesktops.Switch(Tile);
    Exit;
  end;
  Cell := CellAt(X, Y);
  if (Cell < 0) or (Cell <> Pressed) then
  begin
    { A click on nothing closes the overview. }
    if (Cell < 0) and (Pressed < 0) and (Y < StripTop) then
      Close;
    Exit;
  end;
  if RectangleContainsPoint(CloseBox(Cell), X, Y) then
  begin
    Say('view-close ' + FTitles[Cell]);
    ManageWindow(FIds[Cell], ManageClose);
    Exit;
  end;
  Say('view-chose ' + FTitles[Cell]);
  ManageWindow(FIds[Cell], ManageActivate);
  Close;
end;

procedure TTaskView.ActiveChanged;
begin
  inherited ActiveChanged;
  { Another window took the keyboard (a click elsewhere, a program): the
    overview goes. }
  if not Active and Visible then
    Close;
end;

procedure TTaskView.CloseRequested;
begin
  Close;
end;

end.
