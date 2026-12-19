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
  The Pictures page, a small picture viewer: a toolbar with pictures
  from the image list (play, stop, and a button that changes how the
  picture fits), a picture box playing an animation read from a file
  (Gallery.Artwork writes it), a paint box the gallery draws itself,
  moved on by a timer, a list view showing the image list's pictures
  and the icon overlays, and a canvas control - content the program
  draws and scrolls itself, the scroll bars the system's. Every control
  has a hint.

  It prints:

    picture N             the animation was read: N frames
    picture-error TEXT    it could not be
    tick N                the timer's first ticks (1 to 3)
    size-mode N           how the picture fits now (TPictureSizeMode)
    playing 0|1           the animation stopped or started
    canvas-scroll X Y     the canvas control was scrolled (pixels)
    place NAME X Y        picture-border and picture-inside (the
                          animation's border and its transparent
                          middle), picture-box, paint-box, fit-button
}
unit Gallery.PicturesPage;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Controls.ScrollInfo,
  Controls.ToolBar,
  Controls.ListView,
  Controls.PaintBox,
  Controls.PictureBox,
  Controls.CanvasControl,
  Controls.Timers,
  Gallery.PageBase;

type
  { A grid of numbered cells larger than the control: drawn and
    scrolled by the program. }
  TNumberGrid = class(TCanvasControl)
  private
    FLeft: LongInt;
    FTop: LongInt;
    procedure UpdateScrollRanges;
    procedure Scrolled(Sender: TControl; Axis: TScrollAxis; Action: TScrollAction; Position: LongInt);
  protected
    procedure PaintContent(var Canvas: TCanvas); override;
    procedure Layout; override;
  public
    constructor Create(AParent: TControl); override;
  end;

  TPicturesPage = class(TGalleryPage)
  private
    FToolBar: TToolBar;
    FFitButton: TToolButton;
    FPicture: TPictureBox;
    FPaintBox: TPaintBox;
    FList: TListView;
    FGrid: TNumberGrid;
    FTimer: TTimer;
    FTicks: LongInt;
    procedure BuildList;
    procedure PlayClicked(Sender: TControl);
    procedure StopClicked(Sender: TControl);
    procedure FitClicked(Sender: TControl);
    procedure TimerTicked(Sender: TTimer);
    procedure PaintSpinner(Sender: TControl; var Canvas: TCanvas);
    procedure GridScrolled(Sender: TControl; Axis: TScrollAxis; Action: TScrollAction; Position: LongInt);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.SmoothShapes,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.Icons,
  Controls.ListViewBase,
  Controls.PictureGeometry,
  Gallery.Artwork;

const
  TickMilliseconds = 50;
  SpinnerColor = $FF3060C0;
  SpinnerDotColor = $FFF07820;
  { The grid: cells (logical units) and how many. }
  GridCellWidth = 60;
  GridCellHeight = 24;
  GridColumns = 26;
  GridRows = 40;

{ --- TNumberGrid --------------------------------------------------------------- }

constructor TNumberGrid.Create(AParent: TControl);
begin
  inherited Create(AParent);
  Border := CanvasBorderField;
  CanFocus := True;
  OnScroll := @Scrolled;
end;

procedure TNumberGrid.Layout;
begin
  inherited Layout;
  UpdateScrollRanges;
end;

procedure TNumberGrid.UpdateScrollRanges;
var
  Area: TRectangle;
  Info: TScrollInfo;
begin
  Area := ClientPixelArea;
  Info.Minimum := 0;
  Info.Maximum := Scaled(GridColumns * GridCellWidth);
  Info.PageSize := RectangleWidth(Area);
  if FLeft > Info.Maximum - Info.PageSize then
    FLeft := Info.Maximum - Info.PageSize;
  if FLeft < 0 then
    FLeft := 0;
  Info.Position := FLeft;
  Info.TrackPosition := FLeft;
  SetScrollInfo(AxisHorizontal, Info);
  Info.Maximum := Scaled(GridRows * GridCellHeight);
  Info.PageSize := RectangleHeight(Area);
  if FTop > Info.Maximum - Info.PageSize then
    FTop := Info.Maximum - Info.PageSize;
  if FTop < 0 then
    FTop := 0;
  Info.Position := FTop;
  Info.TrackPosition := FTop;
  SetScrollInfo(AxisVertical, Info);
end;

procedure TNumberGrid.Scrolled(Sender: TControl; Axis: TScrollAxis; Action: TScrollAction; Position: LongInt);
begin
  if Action = ScrollEnded then
    Exit;
  if Axis = AxisHorizontal then
    FLeft := Position
  else
    FTop := Position;
  Invalidate;
end;

procedure TNumberGrid.PaintContent(var Canvas: TCanvas);
var
  Column: LongInt;
  Row: LongInt;
  Cell: TRectangle;
  CellWidth: LongInt;
  CellHeight: LongInt;
  Area: TRectangle;
begin
  CellWidth := Scaled(GridCellWidth);
  CellHeight := Scaled(GridCellHeight);
  Area := ClientPixelArea;
  for Row := FTop div CellHeight to GridRows - 1 do
  begin
    if Row * CellHeight - FTop > RectangleHeight(Area) then
      Break;
    for Column := FLeft div CellWidth to GridColumns - 1 do
    begin
      if Column * CellWidth - FLeft > RectangleWidth(Area) then
        Break;
      Cell := MakeRectangle(Column * CellWidth - FLeft, Row * CellHeight - FTop, CellWidth, CellHeight);
      if (Row + Column) mod 2 = 1 then
        FillRectangle(Canvas, Cell, Theme.Face);
      DrawTextInBox(Canvas, ControlFace, Chr(Ord('A') + Column) + IntToStr(Row + 1), Cell, AlignTextCenter,
        Theme.FieldText);
    end;
  end;
end;

{ --- TPicturesPage ------------------------------------------------------------- }

procedure TPicturesPage.Build;
begin
  FToolBar := TToolBar.Create(Self);
  FToolBar.Align := AlignNone;
  FToolBar.SetBounds(PageMargin, PageMargin, 200, 28);
  FToolBar.Images := Context.Images;
  FToolBar.AddImageButton(PlayPicture, '', 'Play the animation', 26, @PlayClicked);
  FToolBar.AddImageButton(StopPicture, '', 'Stop the animation', 26, @StopClicked);
  FToolBar.AddSeparator;
  FFitButton := FToolBar.AddImageButton(ZoomPicture, 'Fit',
    'How the picture fits its box:'#10'normal, stretched, zoomed or centred', 56, @FitClicked);
  FPicture := TPictureBox.Create(Self);
  FPicture.SetBounds(PageMargin, 40, 200, 150);
  FPicture.SizeMode := PictureSizeZoom;
  FPicture.Hint := 'An animated picture (APNG)'#10'written by the gallery and read back';
  { Said, not logged: Build's own changes are not logged. }
  if WriteGalleryAnimation and FPicture.LoadFromFile(AnimationFileName) then
    Context.Say('picture ' + IntToStr(FPicture.FrameCount))
  else
    Context.Say('picture-error ' + FPicture.ErrorText);
  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.SetBounds(216, 40, 100, 100);
  FPaintBox.Hint := 'A paint box the gallery draws, moved on by a timer';
  FPaintBox.OnPaint := @PaintSpinner;
  BuildList;
  AddCaption(Self, 'A canvas control (drawn and scrolled by the program):', PageMargin, 198, 330);
  FGrid := TNumberGrid.Create(Self);
  FGrid.SetBounds(PageMargin, 216, 310, 64);
  FGrid.OnScroll := @GridScrolled;
  FGrid.Hint := 'A canvas control: its content the program''s, its scroll bars the system''s';
  WatchFocus(FGrid, 'canvas');
  FTimer := TTimer.Create(Context.Window);
  FTimer.Interval := TickMilliseconds;
  FTimer.OnTimer := @TimerTicked;
end;

destructor TPicturesPage.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

procedure TPicturesPage.BuildList;
var
  Row: LongInt;
begin
  FList := TListView.Create(Self);
  FList.SetBounds(324, 40, 208, 170);
  FList.AddColumn('Picture', 120);
  FList.Images := Context.Images;
  FList.Hint := 'The image list''s pictures, and stock icons with each overlay';
  Row := FList.AddRow(['Play']);
  FList.Items[Row].ImageIndex := PlayPicture;
  Row := FList.AddRow(['Stop']);
  FList.Items[Row].ImageIndex := StopPicture;
  Row := FList.AddRow(['Zoom']);
  FList.Items[Row].ImageIndex := ZoomPicture;
  Row := FList.AddRow(['Landscape']);
  FList.Items[Row].ImageIndex := PicturePicture;
  Row := FList.AddRow(['Link']);
  FList.Items[Row].IconKind := StockIconFile;
  FList.Items[Row].Overlay := OverlayLink;
  Row := FList.AddRow(['Locked']);
  FList.Items[Row].IconKind := StockIconFolder;
  FList.Items[Row].Overlay := OverlayLocked;
  Row := FList.AddRow(['Synced']);
  FList.Items[Row].IconKind := StockIconDocument;
  FList.Items[Row].Overlay := OverlaySynced;
  Row := FList.AddRow(['Updating']);
  FList.Items[Row].IconKind := StockIconDocument;
  FList.Items[Row].Overlay := OverlayUpdating;
  Row := FList.AddRow(['Attention']);
  FList.Items[Row].IconKind := StockIconFixedDisk;
  FList.Items[Row].Overlay := OverlayAttention;
  FList.ViewMode := ViewLargeIcons;
end;

procedure TPicturesPage.PlayClicked(Sender: TControl);
begin
  FPicture.Play;
  Log('playing ' + IntToStr(Ord(FPicture.Playing)));
end;

procedure TPicturesPage.StopClicked(Sender: TControl);
begin
  FPicture.Stop;
  Log('playing ' + IntToStr(Ord(FPicture.Playing)));
end;

{ Normal, stretched, zoomed, centred, and round again. }
procedure TPicturesPage.FitClicked(Sender: TControl);
begin
  if FPicture.SizeMode >= PictureSizeCenter then
    FPicture.SizeMode := PictureSizeNormal
  else
    FPicture.SizeMode := Succ(FPicture.SizeMode);
  Log('size-mode ' + IntToStr(Ord(FPicture.SizeMode)));
end;

procedure TPicturesPage.TimerTicked(Sender: TTimer);
begin
  Inc(FTicks);
  if FTicks <= 3 then
    Log('tick ' + IntToStr(FTicks));
  if IsShown then
    FPaintBox.Invalidate;
end;

{ A ring with a dot going round it, a step each tick. }
procedure TPicturesPage.PaintSpinner(Sender: TControl; var Canvas: TCanvas);
var
  Size: LongInt;
  Radius: Double;
  Angle: Double;
  CentreX: Double;
  CentreY: Double;
  Dot: LongInt;
begin
  Size := FPaintBox.PixelWidth;
  if FPaintBox.PixelHeight < Size then
    Size := FPaintBox.PixelHeight;
  Dot := Scaled(12);
  Radius := (Size - Dot) / 2;
  CentreX := FPaintBox.PixelWidth / 2;
  CentreY := FPaintBox.PixelHeight / 2;
  DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(CentreX - Radius), Round(CentreY - Radius), Round(2 * Radius),
    Round(2 * Radius)), Scaled(2), SpinnerColor);
  Angle := FTicks * 2 * Pi / 40;
  FillSmoothEllipse(Canvas, MakeRectangle(Round(CentreX + Radius * Cos(Angle)) - Dot div 2,
    Round(CentreY + Radius * Sin(Angle)) - Dot div 2, Dot, Dot), SpinnerDotColor);
end;

procedure TPicturesPage.GridScrolled(Sender: TControl; Axis: TScrollAxis; Action: TScrollAction; Position: LongInt);
begin
  FGrid.Scrolled(Sender, Axis, Action, Position);
  if Action = ScrollEnded then
    Log(Format('canvas-scroll %d %d', [FGrid.FLeft, FGrid.FTop]));
end;

procedure TPicturesPage.TellPlaces;
var
  Shown: TRectangle;
begin
  { The animation's border, two of its 64 pixels in from the left
    halfway down, and its transparent middle near the top left. }
  Shown := FPicture.PictureBounds;
  TellPlace('picture-border', FPicture, Shown.Left + RectangleWidth(Shown) * 2 div AnimationWidth,
    Shown.Top + RectangleHeight(Shown) div 2);
  TellPlace('picture-inside', FPicture, Shown.Left + RectangleWidth(Shown) * 10 div AnimationWidth,
    Shown.Top + RectangleHeight(Shown) * 10 div AnimationHeight);
  TellMiddle('picture-box', FPicture);
  TellMiddle('paint-box', FPaintBox);
  TellMiddle('fit-button', FFitButton);
end;

end.
