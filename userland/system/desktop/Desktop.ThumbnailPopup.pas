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
  The thumbnails over a taskbar button: one for each window of the
  button (its title with its icon, a close button, the window's picture
  as the display server shrinks it, Windowing.WindowThumbnails, and the
  buttons its program put under it). Too many to fit side by side, the
  windows are listed by title instead.

  It is a window above the others that never takes the keyboard and
  does not hold the pointer, so the pointer can go on to other buttons.
  Clicking a thumbnail activates its window, the close button (or a
  middle click) asks it to close, a thumbnail button tells its program
  (Windowing.Shell's PressThumbnailButton). The pointer resting on a
  thumbnail peeks at its window (the others as outlines: the display
  server's RequestPeek) when the taskbar's Peek option is on. The
  pictures are asked for again every second while it shows, so they
  stay live. The taskbar opens it after the pointer has rested on a
  button, and closes it a moment after the pointer left both.

  It says "thumbnails N" when it opens (N windows), "place thumbnail-TITLE
  X Y", "place thumbnail-close-TITLE X Y" and "place
  thumbnail-button-TITLE-NUMBER X Y", and "peek N" and "peek-end" as it
  peeks.
}
unit Desktop.ThumbnailPopup;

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
  TThumbnailCell = record
    WindowId: LongWord;
    Title: string;
    Picture: TImage;
    Buttons: TThumbnailButtons;
  end;

  TThumbnailEvent = procedure(Sender: TObject) of object;

  TThumbnailPopup = class(TControlWindow)
  private
    FWindowList: TWindowList;
    FCells: array of TThumbnailCell;
    FListed: Boolean;
    FHot: LongInt;
    FHotPart: LongInt;
    FPeeking: Boolean;
    FUsePeek: Boolean;
    FOnPointerInside: TThumbnailEvent;
    FOnPointerOutside: TThumbnailEvent;
    FOnDone: TThumbnailEvent;
    function CellWidth: LongInt;
    function CellHeight: LongInt;
    function CellBounds(Index: LongInt): TRectangle;
    function CloseBox(Index: LongInt): TRectangle;
    function PictureBox(Index: LongInt): TRectangle;
    function ButtonBox(Index, Place: LongInt): TRectangle;
    function HasButtons: Boolean;
    procedure FetchPictures;
    procedure PartAt(X, Y: LongInt; out Cell, Part: LongInt);
    procedure PaintCells(Sender: TControl; var Canvas: TCanvas);
    procedure EndPeek;
    procedure TellPlaces;
  protected
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
  public
    { The thumbnails of Windows (their numbers), opening from Anchor (the
      button, screen logical units) for the taskbar AOwner. }
    constructor CreateThumbnails(AOwner: TControlWindow; WindowList: TWindowList; const Windows: array of LongWord;
      const Anchor: TRectangle; UsePeek: Boolean);
    destructor Destroy; override;
    { Shows it and asks for the pictures. }
    procedure Open;
    { The windows it shows (the same: nothing to do). }
    function ShowsWindows(const Windows: array of LongWord): Boolean;
    { The pointer came into it, went out of it; something was chosen (it
      is to close). }
    property OnPointerInside: TThumbnailEvent read FOnPointerInside write FOnPointerInside;
    property OnPointerOutside: TThumbnailEvent read FOnPointerOutside write FOnPointerOutside;
    property OnDone: TThumbnailEvent read FOnDone write FOnDone;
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
  Windowing.Displays,
  Controls.Text,
  Controls.IconTheme,
  Controls.WindowIcons,
  Desktop.TaskIcons,
  Desktop.SmallPictures,
  Desktop.TaskbarPlace,
  Desktop.TaskbarOptions,
  Desktop.Report;

const
  { Logical units. }
  PictureWidth = 200;
  PictureHeight = 120;
  TitleHeight = 24;
  ButtonRowHeight = 28;
  ThumbnailButtonSize = 24;
  ListRowHeight = 26;
  ListWidth = 260;
  Padding = 8;
  RefreshTimer = 1;
  RefreshMilliseconds = 1000;
  PeekTimer = 2;
  PeekMilliseconds = 500;
  { Parts of a cell. }
  PartNone = 0;
  PartCell = 1;
  PartClose = 2;
  PartButton = 3;

function TitleOf(WindowList: TWindowList; Id: LongWord): string;
var
  Index: LongInt;
begin
  Index := WindowList.IndexOf(Id);
  if Index < 0 then
    Result := ''
  else
    Result := WindowList[Index].Title;
end;

constructor TThumbnailPopup.CreateThumbnails(AOwner: TControlWindow; WindowList: TWindowList;
  const Windows: array of LongWord; const Anchor: TRectangle; UsePeek: Boolean);
var
  Index: LongInt;
  Width: LongInt;
  Height: LongInt;
  Left: LongInt;
  Top: LongInt;
  Display: TDisplayInformation;
  Across: Boolean;
begin
  FWindowList := WindowList;
  FUsePeek := UsePeek;
  FHot := -1;
  SetLength(FCells, Length(Windows));
  for Index := 0 to High(Windows) do
  begin
    FCells[Index].WindowId := Windows[Index];
    FCells[Index].Title := TitleOf(WindowList, Windows[Index]);
    FCells[Index].Picture := nil;
    FCells[Index].Buttons := WindowList.ThumbnailButtonsOf(Windows[Index]);
  end;
  Across := IsHorizontal(TaskbarEdge);
  if not DescribeDisplay(0, Display) then
  begin
    Display.LogicalWidth := 1024;
    Display.LogicalHeight := 768;
  end;
  { Too many to show side by side: a list of titles. }
  if Across then
    FListed := Length(FCells) * (PictureWidth + 2 * Padding) + 2 * Padding > Display.LogicalWidth
  else
    FListed := Length(FCells) * (TitleHeight + PictureHeight + ButtonRowHeight + 2 * Padding) >
      Display.LogicalHeight;
  if FListed then
  begin
    Width := ListWidth;
    Height := Length(FCells) * ListRowHeight + 2 * Padding;
  end
  else
  begin
    Height := TitleHeight + PictureHeight + 2 * Padding;
    if HasButtons then
      Inc(Height, ButtonRowHeight);
    Width := PictureWidth + 2 * Padding;
    if Across then
      Width := Length(FCells) * Width + Padding
    else
      Height := Length(FCells) * Height + Padding;
  end;
  PlaceNextToTaskbar(Anchor, Width, Height, Left, Top);
  inherited Create('Thumbnails', Left, Top, Width, Height, WindowTopmost or WindowNoActivate, AOwner);
  Root.OnPaint := @PaintCells;
end;

destructor TThumbnailPopup.Destroy;
var
  Index: LongInt;
begin
  EndPeek;
  for Index := 0 to High(FCells) do
    FCells[Index].Picture.Free;
  inherited Destroy;
end;

function TThumbnailPopup.HasButtons: Boolean;
var
  Index: LongInt;
  Place: LongInt;
begin
  for Index := 0 to High(FCells) do
    for Place := 0 to MaximumThumbnailButtons - 1 do
      if FCells[Index].Buttons[Place].Number <> 0 then
        Exit(True);
  Result := False;
end;

function TThumbnailPopup.ShowsWindows(const Windows: array of LongWord): Boolean;
var
  Index: LongInt;
begin
  if Length(Windows) <> Length(FCells) then
    Exit(False);
  for Index := 0 to High(Windows) do
    if Windows[Index] <> FCells[Index].WindowId then
      Exit(False);
  Result := True;
end;

function TThumbnailPopup.CellWidth: LongInt;
begin
  if FListed then
    Result := PixelWidth - 2 * Scaled(Padding)
  else
    Result := Scaled(PictureWidth + Padding);
end;

function TThumbnailPopup.CellHeight: LongInt;
begin
  if FListed then
    Exit(Scaled(ListRowHeight));
  Result := Scaled(TitleHeight + PictureHeight + Padding);
  if HasButtons then
    Inc(Result, Scaled(ButtonRowHeight));
end;

function TThumbnailPopup.CellBounds(Index: LongInt): TRectangle;
begin
  if FListed or not IsHorizontal(TaskbarEdge) then
    Result := MakeRectangle(Scaled(Padding), Scaled(Padding) + Index * CellHeight, CellWidth, CellHeight)
  else
    Result := MakeRectangle(Scaled(Padding) + Index * (CellWidth + Scaled(Padding)), Scaled(Padding), CellWidth,
      CellHeight);
end;

function TThumbnailPopup.CloseBox(Index: LongInt): TRectangle;
var
  Cell: TRectangle;
  Side: LongInt;
begin
  Cell := CellBounds(Index);
  Side := Scaled(18);
  if FListed then
    Result := MakeRectangle(Cell.Right - Side - Scaled(4), Cell.Top + (RectangleHeight(Cell) - Side) div 2, Side,
      Side)
  else
    Result := MakeRectangle(Cell.Right - Side - Scaled(2), Cell.Top + (Scaled(TitleHeight) - Side) div 2, Side,
      Side);
end;

function TThumbnailPopup.PictureBox(Index: LongInt): TRectangle;
var
  Cell: TRectangle;
begin
  Cell := CellBounds(Index);
  Result := MakeRectangle(Cell.Left + (RectangleWidth(Cell) - Scaled(PictureWidth)) div 2,
    Cell.Top + Scaled(TitleHeight), Scaled(PictureWidth), Scaled(PictureHeight));
end;

function TThumbnailPopup.ButtonBox(Index, Place: LongInt): TRectangle;
var
  Count: LongInt;
  Picture: TRectangle;
  Side: LongInt;
  Left: LongInt;
begin
  Count := 0;
  while (Count < MaximumThumbnailButtons) and (FCells[Index].Buttons[Count].Number <> 0) do
    Inc(Count);
  Picture := PictureBox(Index);
  Side := Scaled(ThumbnailButtonSize);
  Left := (Picture.Left + Picture.Right) div 2 - (Count * (Side + Scaled(4))) div 2;
  Result := MakeRectangle(Left + Place * (Side + Scaled(4)), Picture.Bottom + Scaled(4), Side, Side);
end;

procedure TThumbnailPopup.FetchPictures;
var
  Index: LongInt;
  Picture: TIconPicture;
begin
  if FListed then
    Exit;
  for Index := 0 to High(FCells) do
  begin
    FCells[Index].Title := TitleOf(FWindowList, FCells[Index].WindowId);
    if DescribeWindowThumbnail(FCells[Index].WindowId, Scaled(PictureWidth), Scaled(PictureHeight), Picture) then
    begin
      FCells[Index].Picture.Free;
      FCells[Index].Picture := ImageOfIconPicture(Picture);
    end;
  end;
  Invalidate;
end;

procedure TThumbnailPopup.Open;
begin
  PrepareToReceive;
  FetchPictures;
  Show;
  StartTimer(RefreshTimer, RefreshMilliseconds);
  Say('thumbnails ' + IntToStr(Length(FCells)));
  TellPlaces;
end;

procedure TThumbnailPopup.TellPlaces;
var
  Index: LongInt;
  Place: LongInt;
  Box: TRectangle;
begin
  for Index := 0 to High(FCells) do
  begin
    Box := CellBounds(Index);
    SayPlace('thumbnail-' + FCells[Index].Title, Self, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2);
    Box := CloseBox(Index);
    SayPlace('thumbnail-close-' + FCells[Index].Title, Self, (Box.Left + Box.Right) div 2,
      (Box.Top + Box.Bottom) div 2);
    if not FListed then
      for Place := 0 to MaximumThumbnailButtons - 1 do
        if FCells[Index].Buttons[Place].Number <> 0 then
        begin
          Box := ButtonBox(Index, Place);
          SayPlace(Format('thumbnail-button-%s-%u', [FCells[Index].Title, FCells[Index].Buttons[Place].Number]),
            Self, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2);
        end;
  end;
end;

procedure TThumbnailPopup.PaintCells(Sender: TControl; var Canvas: TCanvas);
var
  Index: LongInt;
  Place: LongInt;
  Cell: TRectangle;
  Box: TRectangle;
  Icon: TRectangle;
  Side: LongInt;
  Glyph: TRectangle;
  Button: TThumbnailButton;
  Picture: TRectangle;
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), Theme.Menu);
  DrawBevel(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), RaisedThemeBevel);
  Side := Scaled(16);
  for Index := 0 to High(FCells) do
  begin
    Cell := CellBounds(Index);
    if Index = FHot then
    begin
      FillRectangle(Canvas, Cell, MixColors(Theme.Menu, Theme.MenuSelection, 64));
      DrawRectangleOutline(Canvas, Cell, Theme.MenuSelection);
    end;
    if FListed then
      Box := Cell
    else
      Box := MakeRectangle(Cell.Left, Cell.Top, RectangleWidth(Cell), Scaled(TitleHeight));
    Icon := MakeRectangle(Box.Left + Scaled(4), Box.Top + (RectangleHeight(Box) - Side) div 2, Side, Side);
    if not DrawTaskIcon(Canvas, FCells[Index].WindowId, Icon) then
      DrawTaskWindowMark(Canvas, Icon);
    DrawTextInBox(Canvas, ControlFace, FCells[Index].Title, MakeRectangle(Icon.Right + Scaled(4), Box.Top,
      RectangleWidth(Box) - Side - Scaled(32), RectangleHeight(Box)), AlignTextLeft, Theme.MenuText);
    { The close button, on the thumbnail under the pointer. }
    if Index = FHot then
    begin
      Box := CloseBox(Index);
      if FHotPart = PartClose then
        FillRectangle(Canvas, Box, Theme.Error);
      Glyph := InflateRectangle(Box, -Scaled(3));
      if not DrawThemeIcon(Canvas, 'action-close', Glyph) then
        DrawRectangleOutline(Canvas, Glyph, Theme.MenuText);
    end;
    if FListed then
      Continue;
    Picture := PictureBox(Index);
    if FCells[Index].Picture <> nil then
    begin
      { Centred in its box (its sides are in the window's proportion). }
      Box := MakeRectangle(Picture.Left + (RectangleWidth(Picture) - FCells[Index].Picture.Width) div 2,
        Picture.Top + (RectangleHeight(Picture) - FCells[Index].Picture.Height) div 2, FCells[Index].Picture.Width,
        FCells[Index].Picture.Height);
      DrawSurface(Canvas, ImageSurface(FCells[Index].Picture), MakeRectangle(0, 0, FCells[Index].Picture.Width,
        FCells[Index].Picture.Height), Box.Left, Box.Top, False, AlphaOpaque);
      DrawRectangleOutline(Canvas, InflateRectangle(Box, 1), Theme.Shadow);
    end
    else
      DrawRectangleOutline(Canvas, Picture, Theme.Shadow);
    for Place := 0 to MaximumThumbnailButtons - 1 do
    begin
      Button := FCells[Index].Buttons[Place];
      if Button.Number = 0 then
        Continue;
      Box := ButtonBox(Index, Place);
      FillRectangle(Canvas, Box, Theme.Face);
      if (Index = FHot) and (FHotPart = PartButton + Place) and Button.Enabled then
        DrawBevel(Canvas, Box, SunkenThemeBevel)
      else
        DrawBevel(Canvas, Box, RaisedThemeBevel);
      Glyph := InflateRectangle(Box, -Scaled(4));
      if not DrawThemeIcon(Canvas, Button.IconName, Glyph) then
        DrawRectangleOutline(Canvas, Glyph, Theme.FaceText);
      if not Button.Enabled then
        FillRectangle(Canvas, Box, WithAlpha(Theme.Face, 160));
    end;
  end;
end;

procedure TThumbnailPopup.PartAt(X, Y: LongInt; out Cell, Part: LongInt);
var
  Index: LongInt;
  Place: LongInt;
begin
  Cell := -1;
  Part := PartNone;
  for Index := 0 to High(FCells) do
  begin
    if not RectangleContainsPoint(CellBounds(Index), X, Y) then
      Continue;
    Cell := Index;
    Part := PartCell;
    if RectangleContainsPoint(CloseBox(Index), X, Y) then
      Part := PartClose
    else if not FListed then
      for Place := 0 to MaximumThumbnailButtons - 1 do
        if (FCells[Index].Buttons[Place].Number <> 0) and RectangleContainsPoint(ButtonBox(Index, Place), X, Y) then
          Part := PartButton + Place;
    Exit;
  end;
end;

procedure TThumbnailPopup.EndPeek;
begin
  StopTimer(PeekTimer);
  if not FPeeking then
    Exit;
  FPeeking := False;
  PeekAtWindow(0, False);
  Say('peek-end');
end;

procedure TThumbnailPopup.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Cell: LongInt;
  Part: LongInt;
begin
  inherited PointerMove(X, Y, Buttons);
  if Assigned(FOnPointerInside) then
    FOnPointerInside(Self);
  PartAt(X, Y, Cell, Part);
  if (Cell = FHot) and (Part = FHotPart) then
    Exit;
  if Cell <> FHot then
  begin
    { Another window: peek at it in a moment. }
    if FPeeking and (Cell >= 0) then
      PeekAtWindow(FCells[Cell].WindowId, True)
    else
      EndPeek;
    if (Cell >= 0) and FUsePeek and not FPeeking then
      StartTimer(PeekTimer, PeekMilliseconds);
  end;
  FHot := Cell;
  FHotPart := Part;
  Invalidate;
end;

procedure TThumbnailPopup.PointerLeave;
begin
  inherited PointerLeave;
  FHot := -1;
  FHotPart := PartNone;
  EndPeek;
  Invalidate;
  if Assigned(FOnPointerOutside) then
    FOnPointerOutside(Self);
end;

procedure TThumbnailPopup.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Cell: LongInt;
  Part: LongInt;
  WindowId: LongWord;
  Thumbnail: TThumbnailButton;
begin
  inherited PointerUp(X, Y, Button);
  PartAt(X, Y, Cell, Part);
  if Cell < 0 then
    Exit;
  WindowId := FCells[Cell].WindowId;
  if (Button = ButtonMiddle) or ((Button = ButtonLeft) and (Part = PartClose)) then
  begin
    Say('thumbnail-close ' + FCells[Cell].Title);
    ManageWindow(WindowId, ManageClose);
    Exit;
  end;
  if Button <> ButtonLeft then
    Exit;
  if Part >= PartButton then
  begin
    Thumbnail := FCells[Cell].Buttons[Part - PartButton];
    if Thumbnail.Enabled then
    begin
      Say(Format('thumbnail-button %u %u', [WindowId, Thumbnail.Number]));
      PressThumbnailButton(WindowId, Thumbnail.Number);
    end;
    Exit;
  end;
  Say('thumbnail-chose ' + FCells[Cell].Title);
  EndPeek;
  ManageWindow(WindowId, ManageActivate);
  if Assigned(FOnDone) then
    FOnDone(Self);
end;

procedure TThumbnailPopup.TimerFired(TimerId: LongWord);
begin
  if TimerId = RefreshTimer then
    FetchPictures
  else if TimerId = PeekTimer then
  begin
    StopTimer(PeekTimer);
    if (FHot >= 0) and FUsePeek then
    begin
      FPeeking := True;
      PeekAtWindow(FCells[FHot].WindowId, True);
      Say(Format('peek %u', [FCells[FHot].WindowId]));
    end;
  end;
end;

procedure TThumbnailPopup.CloseRequested;
begin
  { The taskbar closes it. }
end;

end.
