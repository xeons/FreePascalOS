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
  The sidebar's page thumbnails: each page small, one below the other
  with its label (the document's page label, or its number) under it,
  the current page framed in the accent. A click goes to the page
  (OnPageChosen); the wheel, the scroll bar and the arrow keys scroll.

  The thumbnails come from the same page cache and render queue as the
  pages (thumbnail requests, at the scale that makes a page ThumbWidth
  units wide): CollectWants lists those in view that are missing.
}
unit PdfViewer.Thumbnails;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Messages,
  Controls.Base,
  Controls.ScrollBar,
  Pdf.Document,
  PdfViewer.PageCache,
  PdfViewer.RenderQueue;

type
  TPageChosenEvent = procedure(Sender: TObject; PageIndex: LongInt) of object;

  TPdfThumbnailList = class(TControl)
  private
    FDocument: TPdfDocument;
    FCache: TPageCache;
    FLabels: array of string;
    FScales: array of Double;
    FBoxes: array of TRectangle;
    FContentHeight: LongInt;
    FScrollY: LongInt;
    FCurrent: LongInt;
    FRotation: LongInt;
    FBar: TScrollBar;
    FUpdatingBar: Boolean;
    FOnPageChosen: TPageChosenEvent;
    FOnWantsChanged: TControlEvent;
    procedure Arrange;
    procedure ScrollToPixels(Y: LongInt);
    function ViewWidth: LongInt;
    function ViewHeight: LongInt;
    procedure WantsChanged;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Layout; override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure Wheel(Steps: LongInt); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    procedure ShowDocument(Document: TPdfDocument; Cache: TPageCache; const Labels: array of string);
    procedure SetRotation(Value: LongInt);
    { Frames page Index and scrolls it into view. }
    procedure SetCurrent(Index: LongInt);
    procedure CollectWants(var Requests: TRenderRequests);
    procedure PageRendered(PageIndex: LongInt);
    property OnPageChosen: TPageChosenEvent read FOnPageChosen write FOnPageChosen;
    property OnWantsChanged: TControlEvent read FOnWantsChanged write FOnWantsChanged;
  end;

implementation

uses
  Math,
  Drawing.Colors,
  Drawing.Surfaces,
  Windowing.Connection,
  Windowing.Theme,
  Controls.Text,
  Controls.Keys,
  Pdf.Raster,
  Pdf.Renderer;

const
  { Logical units. }
  ThumbWidth = 110;
  ThumbGap = 12;
  LabelHeight = 18;
  ScrollStep = 60;
  LeftButton = 1;

constructor TPdfThumbnailList.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FBar := TScrollBar.Create(Self);
  FBar.Kind := ScrollVertical;
  FBar.ReportsToParent := True;
  FBar.Visible := False;
end;

procedure TPdfThumbnailList.ShowDocument(Document: TPdfDocument; Cache: TPageCache; const Labels: array of string);
var
  Index: LongInt;
begin
  FDocument := Document;
  FCache := Cache;
  FLabels := nil;
  SetLength(FLabels, Length(Labels));
  for Index := 0 to High(Labels) do
    FLabels[Index] := Labels[Index];
  FCurrent := 0;
  FScrollY := 0;
  FRotation := 0;
  RequestLayout;
  Invalidate;
end;

procedure TPdfThumbnailList.SetRotation(Value: LongInt);
begin
  FRotation := Value;
  RequestLayout;
  Invalidate;
end;

function TPdfThumbnailList.ViewWidth: LongInt;
begin
  Result := RectangleWidth(PixelBounds);
  if FBar.Visible then
    Dec(Result, Scaled(Theme.ScrollBarWidth));
end;

function TPdfThumbnailList.ViewHeight: LongInt;
begin
  Result := RectangleHeight(PixelBounds);
end;

procedure TPdfThumbnailList.Arrange;
var
  Index, Width, Height, Top, Gap: LongInt;
  PageWidth, PageHeight: Double;
  Page: TPdfPage;
begin
  FBoxes := nil;
  FScales := nil;
  FContentHeight := 0;
  if FDocument = nil then
    Exit;
  SetLength(FBoxes, FDocument.PageCount);
  SetLength(FScales, FDocument.PageCount);
  Gap := Scaled(ThumbGap);
  Width := Min(Scaled(ThumbWidth), Max(Scaled(24), ViewWidth - 2 * Gap));
  Top := Gap;
  for Index := 0 to High(FBoxes) do
  begin
    Page := FDocument.Pages[Index];
    PageWidth := 612;
    PageHeight := 792;
    if Page <> nil then
      PageDisplaySize(Page, FRotation, PageWidth, PageHeight);
    PageWidth := Max(PageWidth, 1);
    PageHeight := Max(PageHeight, 1);
    FScales[Index] := Width / PageWidth;
    { Very tall pages are made narrower. }
    if PageHeight * FScales[Index] > Width * 2 then
      FScales[Index] := Width * 2 / PageHeight;
    Height := Max(1, Round(PageHeight * FScales[Index]));
    FBoxes[Index] := MakeRectangle((ViewWidth - Round(PageWidth * FScales[Index])) div 2, Top,
      Max(1, Round(PageWidth * FScales[Index])), Height);
    Top := Top + Height + Scaled(LabelHeight) + Gap;
  end;
  FContentHeight := Top;
end;

procedure TPdfThumbnailList.Layout;
var
  Bar: LongInt;
  Needed: Boolean;
begin
  Arrange;
  Needed := FContentHeight > ViewHeight;
  if Needed <> FBar.Visible then
  begin
    FBar.Visible := Needed;
    Arrange;
  end;
  Bar := Scaled(Theme.ScrollBarWidth);
  FBar.AssignBounds(Unscaled(RectangleWidth(PixelBounds) - Bar), 0, Unscaled(Bar), Unscaled(ViewHeight));
  FUpdatingBar := True;
  try
    FBar.SetRange(0, FContentHeight, ViewHeight);
    FBar.Step := Scaled(ScrollStep);
  finally
    FUpdatingBar := False;
  end;
  ScrollToPixels(FScrollY);
  inherited Layout;
  WantsChanged;
end;

procedure TPdfThumbnailList.ReceiveMessage(var Message: TPostedMessage);
begin
  if (Message.Code = MessageNotify) and (TControl(Message.Parameter1) = FBar) then
  begin
    if (Message.Parameter2 = NotifyChanged) and not FUpdatingBar then
      ScrollToPixels(FBar.Position);
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

procedure TPdfThumbnailList.ScrollToPixels(Y: LongInt);
begin
  Y := EnsureRange(Y, 0, Max(0, FContentHeight - ViewHeight));
  FUpdatingBar := True;
  try
    FBar.Position := Y;
  finally
    FUpdatingBar := False;
  end;
  if Y = FScrollY then
    Exit;
  FScrollY := Y;
  Invalidate;
  WantsChanged;
end;

procedure TPdfThumbnailList.WantsChanged;
begin
  if Assigned(FOnWantsChanged) then
    FOnWantsChanged(Self);
end;

procedure TPdfThumbnailList.SetCurrent(Index: LongInt);
var
  Box: TRectangle;
begin
  if Index = FCurrent then
    Exit;
  FCurrent := Index;
  Invalidate;
  if (Index < 0) or (Index > High(FBoxes)) then
    Exit;
  Box := FBoxes[Index];
  if Box.Top - Scaled(ThumbGap) < FScrollY then
    ScrollToPixels(Box.Top - Scaled(ThumbGap))
  else if Box.Bottom + Scaled(LabelHeight) > FScrollY + ViewHeight then
    ScrollToPixels(Box.Bottom + Scaled(LabelHeight) - ViewHeight);
end;

procedure TPdfThumbnailList.CollectWants(var Requests: TRenderRequests);
var
  Index: LongInt;
  Request: TRenderRequest;
begin
  if (FDocument = nil) or (FCache = nil) or not Visible then
    Exit;
  for Index := 0 to High(FBoxes) do
  begin
    if (FBoxes[Index].Bottom < FScrollY) or (FBoxes[Index].Top > FScrollY + ViewHeight) then
      Continue;
    Request := RenderRequest(Index, FScales[Index], FRotation, True);
    if FCache.Find(Request) <> nil then
      Continue;
    SetLength(Requests, Length(Requests) + 1);
    Requests[High(Requests)] := Request;
  end;
end;

procedure TPdfThumbnailList.PageRendered(PageIndex: LongInt);
begin
  if (PageIndex >= 0) and (PageIndex <= High(FBoxes)) and (FBoxes[PageIndex].Bottom >= FScrollY) and
     (FBoxes[PageIndex].Top <= FScrollY + ViewHeight) then
    Invalidate;
end;

procedure TPdfThumbnailList.Paint(var Canvas: TCanvas);
var
  Index: LongInt;
  Box, LabelBox: TRectangle;
  Entry: TCachedPage;
  Surface: TSurface;
  Frame: LongInt;
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)),
    Theme.Field);
  if (FDocument = nil) or (FCache = nil) then
    Exit;
  Frame := Max(2, Scaled(3));
  for Index := 0 to High(FBoxes) do
  begin
    Box := OffsetRectangle(FBoxes[Index], 0, -FScrollY);
    if (Box.Bottom + Scaled(LabelHeight) < 0) or (Box.Top - Frame > ViewHeight) then
      Continue;
    if Index = FCurrent then
      FillRectangle(Canvas, InflateRectangle(Box, Frame + 1), Theme.Accent)
    else
      DrawRectangleOutline(Canvas, InflateRectangle(Box, 1), $FFB4B8C0);
    Entry := FCache.Find(RenderRequest(Index, FScales[Index], FRotation, True));
    if (Entry <> nil) and (Entry.Raster <> nil) then
    begin
      FCache.Touch(Entry);
      Surface := SurfaceOnPixels(@Entry.Raster.Pixels[0], Entry.Raster.Width, Entry.Raster.Height,
        Entry.Raster.Width * 4);
      DrawSurface(Canvas, Surface, SurfaceBounds(Surface), Box.Left, Box.Top, False, 255);
    end
    else
      FillRectangle(Canvas, Box, ColorWhite);
    LabelBox := MakeRectangle(0, Box.Bottom + Frame, ViewWidth, Scaled(LabelHeight) - Frame);
    if Index <= High(FLabels) then
      DrawTextInBox(Canvas, ControlFace, FLabels[Index], LabelBox, AlignTextCenter, Theme.FieldText);
  end;
end;

procedure TPdfThumbnailList.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
  Box: TRectangle;
begin
  inherited PointerDown(X, Y, Button);
  if Button <> LeftButton then
    Exit;
  for Index := 0 to High(FBoxes) do
  begin
    Box := OffsetRectangle(FBoxes[Index], 0, -FScrollY);
    Box.Left := 0;
    Box.Right := ViewWidth;
    Box.Bottom := Box.Bottom + Scaled(LabelHeight);
    if RectangleContainsPoint(Box, X, Y) then
    begin
      SetCurrent(Index);
      if Assigned(FOnPageChosen) then
        FOnPageChosen(Self, Index);
      Exit;
    end;
  end;
end;

procedure TPdfThumbnailList.Wheel(Steps: LongInt);
begin
  ScrollToPixels(FScrollY - Steps * Scaled(ScrollStep));
end;

function TPdfThumbnailList.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Target: LongInt;
begin
  Target := -1;
  case Code of
    KeyArrowUp: Target := FCurrent - 1;
    KeyArrowDown: Target := FCurrent + 1;
    KeyHome: Target := 0;
    KeyEnd: Target := High(FBoxes);
  end;
  if (Target < 0) or (Target > High(FBoxes)) then
    Exit(inherited KeyDown(Code, Character, Modifiers));
  SetCurrent(Target);
  if Assigned(FOnPageChosen) then
    FOnPageChosen(Self, Target);
  Result := True;
end;

end.
