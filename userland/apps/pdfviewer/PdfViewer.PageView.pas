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
  The PDF viewer's pages: a scrolling view of the document's pages in
  one of three arrangements (PdfViewer.PageLayout: continuous, single
  page, two-up), at a zoom that fits the width, fits the page or is
  chosen (10 % to 400 %; 100 % is the page's printed size on a 96 dpi
  display), turned in quarter turns.

  It paints what the page cache (PdfViewer.PageCache) holds; a page not
  rendered yet at this zoom is shown from a raster at another zoom,
  stretched, or as a white page with a light border, and the window is
  asked to render it (OnWantsChanged; CollectWants lists the pages in
  view and one either side). Over the pages go the find highlights
  (every match of the query, the current one stronger) and the
  selection.

  The pointer: dragging selects the text between the press and the
  pointer, in the page's content order; a link under the pointer shows
  the hand and is followed by a click (OnLink). Ctrl+wheel zooms about
  the pointer. The keys: arrows scroll, Page Up and Page Down (and
  Space) go a screen at a time, Home and End to the first and last page.
  The zoom keeps the spot in the middle of the view (or under the
  pointer) where it was.

  Painting and the pointer are in PdfViewer.PageView.Painting.inc and
  PdfViewer.PageView.Pointer.inc.
}
unit PdfViewer.PageView;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  { Before Drawing.Rectangles: its rectangle functions are the ones meant
    when the names meet. }
  Pdf.Geometry,
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Messages,
  Controls.Base,
  Controls.ScrollBar,
  Pdf.Document,
  Pdf.Navigation,
  Pdf.TextExtraction,
  PdfViewer.PageLayout,
  PdfViewer.PageMapping,
  PdfViewer.PageCache,
  PdfViewer.RenderQueue,
  PdfViewer.TextSearch;

const
  SmallestZoom = 0.1;
  LargestZoom = 4.0;

type
  TPdfLinkEvent = procedure(Sender: TObject; const Link: TPdfLink) of object;

  { A spot of a page: which page and where in it (0 to 1 across and
    down), and where it was in the view. }
  TViewAnchor = record
    Page: LongInt;
    AcrossPage: Double;
    DownPage: Double;
    ViewX: LongInt;
    ViewY: LongInt;
  end;

  TPdfPageView = class(TControl)
  private
    FDocument: TPdfDocument;
    FCache: TPageCache;
    FTexts: TDocumentTexts;
    FExtents: TPageExtents;
    FArrangement: TPageArrangement;
    FViewMode: TPageViewMode;
    FZoomMode: TZoomMode;
    FZoom: Double;
    FScale: Double;
    FRotation: LongInt;
    FCurrentPage: LongInt;
    FScrollX: LongInt;
    FScrollY: LongInt;
    FViewWidth: LongInt;
    FViewHeight: LongInt;
    FVerticalBar: TScrollBar;
    FHorizontalBar: TScrollBar;
    FUpdatingBars: Boolean;
    FLinks: array of TPdfLinks;
    FLinksRead: array of Boolean;
    { The selection: characters of one page. }
    FSelectionPage: LongInt;
    FSelectionAnchor: LongInt;
    FSelectionEnd: LongInt;
    FSelecting: Boolean;
    FPressedLink: LongInt;
    FPressedLinkPage: LongInt;
    FPointerX: LongInt;
    FPointerY: LongInt;
    FPendingAnchor: TViewAnchor;
    FHasPendingAnchor: Boolean;
    FOnPageChanged: TControlEvent;
    FOnZoomChanged: TControlEvent;
    FOnWantsChanged: TControlEvent;
    FOnSelectionChanged: TControlEvent;
    FOnLink: TPdfLinkEvent;
    function PixelsPerPoint: Double;
    procedure ReadExtents;
    procedure Arrange;
    procedure PlaceScrollBars;
    procedure UpdateScrollBars;
    procedure ScrollToPixels(X, Y: LongInt);
    procedure UpdateCurrentPage;
    function AnchorAt(ViewX, ViewY: LongInt): TViewAnchor;
    procedure RestoreAnchor(const Anchor: TViewAnchor);
    procedure ChangeZoom(Mode: TZoomMode; Factor: Double; const Anchor: TViewAnchor);
    function CenterAnchor: TViewAnchor;
    function PageBox(Index: LongInt): TRectangle;
    function MappingOf(Index: LongInt): TPageMapping;
    function LinksOf(Index: LongInt): TPdfLinks;
    function LinkAt(X, Y: LongInt; out PageIndex: LongInt): LongInt;
    function CharacterAtPoint(PageIndex, X, Y: LongInt; Slack: Double): LongInt;
    procedure WantsChanged;
    procedure ScrollBy(DeltaX, DeltaY: LongInt);
    procedure PageStep(Direction: LongInt);
    procedure PaintPage(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle);
    procedure PaintCharacterRuns(var Canvas: TCanvas; PageText: TPdfPageText; const Mapping: TPageMapping;
      First, Last: LongInt; Fill, Outline: LongWord);
    procedure PaintHighlights(var Canvas: TCanvas; Index: LongInt);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Layout; override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure Wheel(Steps: LongInt); override;
    procedure HorizontalWheel(Steps: LongInt); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { Shows Document (nil: none), its pages from Cache, its text from
      Texts (all three the caller's). }
    procedure ShowDocument(Document: TPdfDocument; Cache: TPageCache; Texts: TDocumentTexts);
    { Adds the pages the view wants rendered, most wanted first. }
    procedure CollectWants(var Requests: TRenderRequests);
    { A page was rendered: painted again if it shows. }
    procedure PageRendered(PageIndex: LongInt);
    procedure GoToPage(Index: LongInt);
    procedure GoToDestination(const Destination: TPdfDestination);
    procedure SetZoomFactor(Factor: Double);
    procedure FitWidth;
    procedure FitPage;
    procedure ZoomIn;
    procedure ZoomOut;
    procedure ZoomAboutPointer(Factor: Double);
    procedure Rotate(Degrees: LongInt);
    procedure SetViewMode(Mode: TPageViewMode);
    { The find highlights changed, or the current match: shows it. }
    procedure ShowCurrentMatch;
    procedure FindHighlightsChanged;
    procedure SelectAllOfPage;
    procedure ClearSelection;
    function SelectedText: string;
    function HasSelection: Boolean;
    function PageCount: LongInt;
    property Document: TPdfDocument read FDocument;
    property ViewMode: TPageViewMode read FViewMode;
    property ZoomMode: TZoomMode read FZoomMode;
    { The zoom shown (1 is 100 %). }
    property Zoom: Double read FZoom;
    { Pixels per point now. }
    property RenderScale: Double read FScale;
    property Rotation: LongInt read FRotation;
    property CurrentPage: LongInt read FCurrentPage;
    property OnPageChanged: TControlEvent read FOnPageChanged write FOnPageChanged;
    property OnZoomChanged: TControlEvent read FOnZoomChanged write FOnZoomChanged;
    property OnWantsChanged: TControlEvent read FOnWantsChanged write FOnWantsChanged;
    property OnSelectionChanged: TControlEvent read FOnSelectionChanged write FOnSelectionChanged;
    property OnLink: TPdfLinkEvent read FOnLink write FOnLink;
  end;

{ The next zoom step up or down from Factor (10 %, 25 %, 33 %, 50 %, 67 %,
  75 %, 100 %, 125 %, 150 %, 200 %, 300 %, 400 %). }
function ZoomedIn(Factor: Double): Double;
function ZoomedOut(Factor: Double): Double;

implementation

uses
  Math,
  Drawing.Colors,
  Drawing.Surfaces,
  Drawing.Scaling,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Theme,
  Windowing.Protocol,
  Abi.SystemCalls,
  Pdf.Raster,
  Pdf.Renderer,
  Controls.Keys;

const
  ZoomSteps: array[0..11] of Double = (0.1, 0.25, 1 / 3, 0.5, 2 / 3, 0.75, 1, 1.25, 1.5, 2, 3, 4);
  { Logical units. }
  PageGap = 10;
  LineStep = 40;
  WheelStep = 60;
  LeftButton = 1; { The button number (ButtonLeft); held buttons come as a mask of 1 shl it. }

function ZoomedIn(Factor: Double): Double;
var
  Index: LongInt;
begin
  for Index := 0 to High(ZoomSteps) do
    if ZoomSteps[Index] > Factor + 1e-3 then
      Exit(ZoomSteps[Index]);
  Result := LargestZoom;
end;

function ZoomedOut(Factor: Double): Double;
var
  Index: LongInt;
begin
  for Index := High(ZoomSteps) downto 0 do
    if ZoomSteps[Index] < Factor - 1e-3 then
      Exit(ZoomSteps[Index]);
  Result := SmallestZoom;
end;

constructor TPdfPageView.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FZoomMode := ZoomFitWidth;
  FZoom := 1;
  FScale := 1;
  FSelectionPage := -1;
  FPressedLink := -1;
  FVerticalBar := TScrollBar.Create(Self);
  FVerticalBar.Kind := ScrollVertical;
  FVerticalBar.ReportsToParent := True;
  FVerticalBar.Visible := False;
  FHorizontalBar := TScrollBar.Create(Self);
  FHorizontalBar.Kind := ScrollHorizontal;
  FHorizontalBar.ReportsToParent := True;
  FHorizontalBar.Visible := False;
end;

function TPdfPageView.PageCount: LongInt;
begin
  Result := Length(FExtents);
end;

function TPdfPageView.PixelsPerPoint: Double;
begin
  { 100 %: a point is 96 / 72 logical units. }
  Result := Scaled(9600) / 7200;
end;

procedure TPdfPageView.ShowDocument(Document: TPdfDocument; Cache: TPageCache; Texts: TDocumentTexts);
begin
  FDocument := Document;
  FCache := Cache;
  FTexts := Texts;
  FRotation := 0;
  FCurrentPage := 0;
  FScrollX := 0;
  FScrollY := 0;
  FLinks := nil;
  FLinksRead := nil;
  FSelectionPage := -1;
  FSelecting := False;
  FHasPendingAnchor := False;
  if FDocument <> nil then
  begin
    SetLength(FLinks, FDocument.PageCount);
    SetLength(FLinksRead, FDocument.PageCount);
  end;
  ReadExtents;
  FArrangement.Pages := nil;
  FArrangement.ContentWidth := 0;
  FArrangement.ContentHeight := 0;
  RequestLayout;
  Invalidate;
  if Assigned(FOnPageChanged) then
    FOnPageChanged(Self);
end;

procedure TPdfPageView.ReadExtents;
var
  Index: LongInt;
  Page: TPdfPage;
begin
  FExtents := nil;
  if FDocument = nil then
    Exit;
  SetLength(FExtents, FDocument.PageCount);
  for Index := 0 to High(FExtents) do
  begin
    Page := FDocument.Pages[Index];
    if Page <> nil then
      PageDisplaySize(Page, FRotation, FExtents[Index].Width, FExtents[Index].Height)
    else
    begin
      FExtents[Index].Width := 612;
      FExtents[Index].Height := 792;
    end;
    if not (FExtents[Index].Width > 1) then
      FExtents[Index].Width := 1;
    if not (FExtents[Index].Height > 1) then
      FExtents[Index].Height := 1;
  end;
end;

{ --- Layout and scrolling ------------------------------------------------------------- }

{ The zoom from its mode and the pages placed at it, for a view of
  FViewWidth x FViewHeight. }
procedure TPdfPageView.Arrange;
var
  Gap: LongInt;
begin
  Gap := Scaled(PageGap);
  case FZoomMode of
    ZoomFitWidth: FScale := FitWidthScale(FExtents, FViewMode, FCurrentPage, FViewWidth, Gap);
    ZoomFitPage: FScale := FitPageScale(FExtents, FViewMode, FCurrentPage, FViewWidth, FViewHeight, Gap);
  else
    FScale := FZoom * PixelsPerPoint;
  end;
  FScale := EnsureRange(FScale, SmallestZoom * PixelsPerPoint, LargestZoom * PixelsPerPoint);
  FZoom := FScale / PixelsPerPoint;
  FArrangement := ArrangePages(FExtents, FScale, FViewMode, FCurrentPage, FViewWidth, Gap);
end;

procedure TPdfPageView.PlaceScrollBars;
var
  Width, Height, Bar: LongInt;
  NeedVertical, NeedHorizontal: Boolean;
  Round_: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  Height := RectangleHeight(PixelBounds);
  Bar := Scaled(Theme.ScrollBarWidth);
  NeedVertical := False;
  NeedHorizontal := False;
  { Until the bars settle: one bar taking room may need the other, and a
    fitted zoom changes with the room. The pages stay arranged for the
    room the bars finally leave. }
  for Round_ := 1 to 4 do
  begin
    FViewWidth := Max(1, Width - Ord(NeedVertical) * Bar);
    FViewHeight := Max(1, Height - Ord(NeedHorizontal) * Bar);
    Arrange;
    if (NeedVertical = (FArrangement.ContentHeight > FViewHeight)) and
       (NeedHorizontal = (FArrangement.ContentWidth > FViewWidth)) then
      Break;
    { Bars only come, never go, so this ends. }
    NeedVertical := NeedVertical or (FArrangement.ContentHeight > FViewHeight);
    NeedHorizontal := NeedHorizontal or (FArrangement.ContentWidth > FViewWidth);
  end;
  FUpdatingBars := True;
  try
    FVerticalBar.Visible := NeedVertical;
    FHorizontalBar.Visible := NeedHorizontal;
    if NeedVertical then
      FVerticalBar.AssignBounds(Unscaled(Width - Bar), 0, Unscaled(Bar), Unscaled(FViewHeight));
    if NeedHorizontal then
      FHorizontalBar.AssignBounds(0, Unscaled(Height - Bar), Unscaled(FViewWidth), Unscaled(Bar));
  finally
    FUpdatingBars := False;
  end;
end;

procedure TPdfPageView.Layout;
begin
  PlaceScrollBars;
  if FHasPendingAnchor then
  begin
    FHasPendingAnchor := False;
    RestoreAnchor(FPendingAnchor);
  end
  else
    ScrollToPixels(FScrollX, FScrollY);
  UpdateScrollBars;
  inherited Layout;
  WantsChanged;
end;

procedure TPdfPageView.UpdateScrollBars;
begin
  FUpdatingBars := True;
  try
    FVerticalBar.SetRange(0, FArrangement.ContentHeight, FViewHeight);
    FVerticalBar.Step := Scaled(LineStep);
    FVerticalBar.Position := FScrollY;
    FHorizontalBar.SetRange(0, FArrangement.ContentWidth, FViewWidth);
    FHorizontalBar.Step := Scaled(LineStep);
    FHorizontalBar.Position := FScrollX;
  finally
    FUpdatingBars := False;
  end;
end;

procedure TPdfPageView.ReceiveMessage(var Message: TPostedMessage);
begin
  if (Message.Code = MessageNotify) and ((TControl(Message.Parameter1) = FVerticalBar) or
     (TControl(Message.Parameter1) = FHorizontalBar)) then
  begin
    if (Message.Parameter2 = NotifyChanged) and not FUpdatingBars then
      ScrollToPixels(FHorizontalBar.Position, FVerticalBar.Position);
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

procedure TPdfPageView.ScrollToPixels(X, Y: LongInt);
begin
  X := EnsureRange(X, 0, Max(0, FArrangement.ContentWidth - FViewWidth));
  Y := EnsureRange(Y, 0, Max(0, FArrangement.ContentHeight - FViewHeight));
  if (X = FScrollX) and (Y = FScrollY) then
    Exit;
  FScrollX := X;
  FScrollY := Y;
  UpdateScrollBars;
  UpdateCurrentPage;
  Invalidate;
  WantsChanged;
end;

procedure TPdfPageView.ScrollBy(DeltaX, DeltaY: LongInt);
begin
  ScrollToPixels(FScrollX + DeltaX, FScrollY + DeltaY);
end;

procedure TPdfPageView.UpdateCurrentPage;
var
  Page: LongInt;
begin
  if (FViewMode = ViewSinglePage) or (Length(FExtents) = 0) then
    Exit;
  Page := PageAtLine(FArrangement, FScrollY + FViewHeight div 3);
  if (Page >= 0) and (Page <> FCurrentPage) then
  begin
    FCurrentPage := Page;
    if Assigned(FOnPageChanged) then
      FOnPageChanged(Self);
  end;
end;

{ The page's box in the view's pixels. }
function TPdfPageView.PageBox(Index: LongInt): TRectangle;
begin
  Result := OffsetRectangle(FArrangement.Pages[Index], -FScrollX, -FScrollY);
end;

function TPdfPageView.MappingOf(Index: LongInt): TPageMapping;
var
  Box: TRectangle;
begin
  Box := PageBox(Index);
  Result := MapPage(FDocument.Pages[Index], FScale, FRotation, Box.Left, Box.Top);
end;

procedure TPdfPageView.WantsChanged;
begin
  if Assigned(FOnWantsChanged) then
    FOnWantsChanged(Self);
end;

procedure TPdfPageView.CollectWants(var Requests: TRenderRequests);
var
  Index, First, Last: LongInt;
  View: TRectangle;
  Common: TRectangle;

  procedure Want(Page: LongInt);
  var
    Request: TRenderRequest;
  begin
    if (Page < 0) or (Page > High(FExtents)) or RectangleIsEmpty(FArrangement.Pages[Page]) then
      Exit;
    Request := RenderRequest(Page, FScale, FRotation, False);
    if (FCache <> nil) and (FCache.Find(Request) <> nil) then
      Exit;
    SetLength(Requests, Length(Requests) + 1);
    Requests[High(Requests)] := Request;
  end;

begin
  { Nothing until the pages are placed for this document. }
  if (FDocument = nil) or (Length(FExtents) = 0) or (Length(FArrangement.Pages) <> Length(FExtents)) then
    Exit;
  View := MakeRectangle(FScrollX, FScrollY, FViewWidth, FViewHeight);
  First := -1;
  Last := -1;
  for Index := 0 to High(FExtents) do
    if IntersectRectangles(FArrangement.Pages[Index], View, Common) then
    begin
      if First < 0 then
        First := Index;
      Last := Index;
    end;
  if First < 0 then
    Exit;
  { The middle of the view first. }
  if (FCurrentPage >= First) and (FCurrentPage <= Last) then
    Want(FCurrentPage);
  for Index := First to Last do
    Want(Index);
  Want(Last + 1);
  Want(First - 1);
  if FViewMode = ViewTwoUp then
  begin
    Want(Last + 2);
    Want(First - 2);
  end;
end;

procedure TPdfPageView.PageRendered(PageIndex: LongInt);
var
  Common: TRectangle;
begin
  if (PageIndex < 0) or (PageIndex > High(FArrangement.Pages)) then
    Exit;
  if IntersectRectangles(PageBox(PageIndex), MakeRectangle(0, 0, FViewWidth, FViewHeight), Common) then
    InvalidatePart(Common);
end;

{ --- Zoom and turns ------------------------------------------------------------------ }

function TPdfPageView.AnchorAt(ViewX, ViewY: LongInt): TViewAnchor;
var
  Box: TRectangle;
begin
  Result.ViewX := ViewX;
  Result.ViewY := ViewY;
  Result.Page := PageAtLine(FArrangement, FScrollY + ViewY);
  Result.AcrossPage := 0.5;
  Result.DownPage := 0;
  if Result.Page < 0 then
    Exit;
  Box := FArrangement.Pages[Result.Page];
  if RectangleWidth(Box) > 0 then
    Result.AcrossPage := (FScrollX + ViewX - Box.Left) / RectangleWidth(Box);
  if RectangleHeight(Box) > 0 then
    Result.DownPage := (FScrollY + ViewY - Box.Top) / RectangleHeight(Box);
end;

function TPdfPageView.CenterAnchor: TViewAnchor;
begin
  Result := AnchorAt(FViewWidth div 2, FViewHeight div 2);
end;

procedure TPdfPageView.RestoreAnchor(const Anchor: TViewAnchor);
var
  Box: TRectangle;
begin
  if (Anchor.Page < 0) or (Anchor.Page > High(FArrangement.Pages)) or
     RectangleIsEmpty(FArrangement.Pages[Anchor.Page]) then
  begin
    ScrollToPixels(FScrollX, FScrollY);
    Exit;
  end;
  Box := FArrangement.Pages[Anchor.Page];
  { Set directly: the old place means nothing at the new size. }
  FScrollX := -1;
  ScrollToPixels(Box.Left + Round(Anchor.AcrossPage * RectangleWidth(Box)) - Anchor.ViewX,
    Box.Top + Round(Anchor.DownPage * RectangleHeight(Box)) - Anchor.ViewY);
end;

procedure TPdfPageView.ChangeZoom(Mode: TZoomMode; Factor: Double; const Anchor: TViewAnchor);
begin
  FZoomMode := Mode;
  if Mode = ZoomCustom then
    FZoom := EnsureRange(Factor, SmallestZoom, LargestZoom);
  FPendingAnchor := Anchor;
  FHasPendingAnchor := True;
  RequestLayout;
  Invalidate;
  { Laid out now, so the zoom reported is the new one. }
  if Host <> nil then
    Host.PerformPendingLayout;
  if Assigned(FOnZoomChanged) then
    FOnZoomChanged(Self);
end;

procedure TPdfPageView.SetZoomFactor(Factor: Double);
begin
  ChangeZoom(ZoomCustom, Factor, CenterAnchor);
end;

procedure TPdfPageView.FitWidth;
begin
  ChangeZoom(ZoomFitWidth, FZoom, CenterAnchor);
end;

procedure TPdfPageView.FitPage;
var
  Anchor: TViewAnchor;
begin
  Anchor := AnchorAt(0, 0);
  Anchor.Page := FCurrentPage;
  Anchor.AcrossPage := 0.5;
  Anchor.DownPage := 0.5;
  Anchor.ViewX := FViewWidth div 2;
  Anchor.ViewY := FViewHeight div 2;
  ChangeZoom(ZoomFitPage, FZoom, Anchor);
end;

procedure TPdfPageView.ZoomIn;
begin
  SetZoomFactor(ZoomedIn(FZoom));
end;

procedure TPdfPageView.ZoomOut;
begin
  SetZoomFactor(ZoomedOut(FZoom));
end;

procedure TPdfPageView.ZoomAboutPointer(Factor: Double);
begin
  ChangeZoom(ZoomCustom, Factor, AnchorAt(EnsureRange(FPointerX, 0, FViewWidth), EnsureRange(FPointerY, 0,
    FViewHeight)));
end;

procedure TPdfPageView.Rotate(Degrees: LongInt);
var
  Anchor: TViewAnchor;
begin
  FRotation := ((FRotation + Degrees) mod 360 + 360) mod 360;
  Anchor := CenterAnchor;
  Anchor.AcrossPage := 0.5;
  Anchor.DownPage := 0;
  Anchor.ViewY := Scaled(PageGap);
  Anchor.Page := FCurrentPage;
  ReadExtents;
  ChangeZoom(FZoomMode, FZoom, Anchor);
end;

procedure TPdfPageView.SetViewMode(Mode: TPageViewMode);
var
  Anchor: TViewAnchor;
begin
  if Mode = FViewMode then
    Exit;
  Anchor := CenterAnchor;
  Anchor.Page := FCurrentPage;
  FViewMode := Mode;
  ChangeZoom(FZoomMode, FZoom, Anchor);
end;

{ --- Going places ------------------------------------------------------------------- }

procedure TPdfPageView.GoToPage(Index: LongInt);
var
  Anchor: TViewAnchor;
begin
  if Length(FExtents) = 0 then
    Exit;
  { The pages placed for the document and size there are now. }
  if Host <> nil then
    Host.PerformPendingLayout;
  Index := EnsureRange(Index, 0, High(FExtents));
  Anchor.Page := Index;
  Anchor.AcrossPage := 0.5;
  Anchor.DownPage := 0;
  Anchor.ViewX := FViewWidth div 2;
  Anchor.ViewY := Scaled(PageGap);
  if FViewMode = ViewSinglePage then
  begin
    FCurrentPage := Index;
    FPendingAnchor := Anchor;
    FHasPendingAnchor := True;
    RequestLayout;
    Invalidate;
    if Host <> nil then
    Host.PerformPendingLayout;
  end
  else
  begin
    RestoreAnchor(Anchor);
    FCurrentPage := Index;
  end;
  if Assigned(FOnPageChanged) then
    FOnPageChanged(Self);
end;

procedure TPdfPageView.GoToDestination(const Destination: TPdfDestination);
var
  Mapping: TPageMapping;
  Spot: TPdfPoint;
  Page: TPdfPage;
  X, Y: Double;
begin
  if (Destination.PageIndex < 0) or (Destination.PageIndex >= PageCount) then
    Exit;
  case Destination.Kind of
    DestinationFit: ChangeZoom(ZoomFitPage, FZoom, CenterAnchor);
    DestinationFitWidth: ChangeZoom(ZoomFitWidth, FZoom, CenterAnchor);
    DestinationXyz:
      if not IsNan(Destination.Zoom) and (Destination.Zoom > 0) then
        ChangeZoom(ZoomCustom, Destination.Zoom, CenterAnchor);
  end;
  GoToPage(Destination.PageIndex);
  Page := FDocument.Pages[Destination.PageIndex];
  if Page = nil then
    Exit;
  X := Destination.Left;
  Y := Destination.Top;
  if IsNan(Y) and IsNan(X) then
    Exit;
  if IsNan(X) then
    X := Page.CropBox.Left;
  if IsNan(Y) then
    Y := Page.CropBox.Top;
  Mapping := MappingOf(Destination.PageIndex);
  Spot := PageToViewPoint(Mapping, X, Y);
  { The top moves to the spot; across only when it is out of view. }
  if (Spot.X >= 0) and (Spot.X < FViewWidth) then
    ScrollBy(0, Round(Spot.Y) - Scaled(PageGap))
  else
    ScrollBy(Round(Spot.X) - Scaled(PageGap), Round(Spot.Y) - Scaled(PageGap));
end;

{ A screen down (1) or up (-1); in single page mode past the page's end
  to the next page. }
procedure TPdfPageView.PageStep(Direction: LongInt);
var
  Before: LongInt;
begin
  Before := FScrollY;
  ScrollBy(0, Direction * Max(1, FViewHeight - Scaled(LineStep)));
  if (FViewMode = ViewSinglePage) and (FScrollY = Before) then
  begin
    if (Direction > 0) and (FCurrentPage < PageCount - 1) then
      GoToPage(FCurrentPage + 1)
    else if (Direction < 0) and (FCurrentPage > 0) then
    begin
      GoToPage(FCurrentPage - 1);
      ScrollBy(0, FArrangement.ContentHeight);
    end;
  end;
end;

{ --- Links and text ---------------------------------------------------------------- }

function TPdfPageView.LinksOf(Index: LongInt): TPdfLinks;
begin
  Result := nil;
  if (FDocument = nil) or (Index < 0) or (Index > High(FLinks)) then
    Exit;
  if not FLinksRead[Index] then
  begin
    FLinksRead[Index] := True;
    try
      FLinks[Index] := PageLinks(FDocument, Index);
    except
      on Exception do
        FLinks[Index] := nil;
    end;
  end;
  Result := FLinks[Index];
end;

function TPdfPageView.LinkAt(X, Y: LongInt; out PageIndex: LongInt): LongInt;
var
  Links: TPdfLinks;
  Index: LongInt;
  Spot: TPdfPoint;
begin
  Result := -1;
  PageIndex := PageAtPoint(FArrangement, X + FScrollX, Y + FScrollY);
  if PageIndex < 0 then
    Exit;
  Links := LinksOf(PageIndex);
  if Length(Links) = 0 then
    Exit;
  Spot := ViewToPagePoint(MappingOf(PageIndex), X, Y);
  for Index := 0 to High(Links) do
    if PointInRectangle(Links[Index].Area, Spot.X, Spot.Y) then
      Exit(Index);
end;

function TPdfPageView.CharacterAtPoint(PageIndex, X, Y: LongInt; Slack: Double): LongInt;
var
  PageText: TPdfPageText;
  Spot: TPdfPoint;
begin
  Result := -1;
  if (FTexts = nil) or (PageIndex < 0) then
    Exit;
  PageText := FTexts.TextOf(PageIndex);
  if PageText = nil then
    Exit;
  Spot := ViewToTextPoint(MappingOf(PageIndex), X, Y);
  Result := PageText.CharacterAt(Spot.X, Spot.Y, Slack);
end;

function TPdfPageView.HasSelection: Boolean;
begin
  Result := (FSelectionPage >= 0) and (FSelectionAnchor >= 0) and (FSelectionEnd >= 0);
end;

function TPdfPageView.SelectedText: string;
var
  PageText: TPdfPageText;
begin
  Result := '';
  if not HasSelection then
    Exit;
  PageText := FTexts.TextOf(FSelectionPage);
  if PageText <> nil then
    Result := PageText.TextBetween(Min(FSelectionAnchor, FSelectionEnd), Max(FSelectionAnchor, FSelectionEnd));
end;

procedure TPdfPageView.SelectAllOfPage;
var
  PageText: TPdfPageText;
begin
  if (FTexts = nil) or (PageCount = 0) then
    Exit;
  PageText := FTexts.TextOf(FCurrentPage);
  if (PageText = nil) or (PageText.Count = 0) then
    Exit;
  FSelectionPage := FCurrentPage;
  FSelectionAnchor := 0;
  FSelectionEnd := PageText.Count - 1;
  Invalidate;
  if Assigned(FOnSelectionChanged) then
    FOnSelectionChanged(Self);
end;

procedure TPdfPageView.ClearSelection;
begin
  if FSelectionPage < 0 then
    Exit;
  FSelectionPage := -1;
  Invalidate;
  if Assigned(FOnSelectionChanged) then
    FOnSelectionChanged(Self);
end;

procedure TPdfPageView.FindHighlightsChanged;
begin
  Invalidate;
end;

procedure TPdfPageView.ShowCurrentMatch;
var
  PageText: TPdfPageText;
  Matches: TTextMatches;
  Page, Index: LongInt;
  Mapping: TPageMapping;
  Area: TRectangle;
begin
  Invalidate;
  if FTexts = nil then
    Exit;
  Page := FTexts.CurrentPage;
  Index := FTexts.CurrentIndex;
  if Page < 0 then
    Exit;
  Matches := FTexts.MatchesOf(Page);
  PageText := FTexts.TextOf(Page);
  if (PageText = nil) or (Index < 0) or (Index > High(Matches)) then
    Exit;
  if (FViewMode = ViewSinglePage) and (Page <> FCurrentPage) then
    GoToPage(Page)
  else if (Page > High(FArrangement.Pages)) or RectangleIsEmpty(FArrangement.Pages[Page]) then
    GoToPage(Page);
  if Page > High(FArrangement.Pages) then
    Exit;
  Mapping := MappingOf(Page);
  Area := TextQuadToView(Mapping, PageText[Matches[Index].First].Quad);
  { Brought into view with some room round it. }
  if (Area.Top < Scaled(PageGap)) or (Area.Bottom > FViewHeight - Scaled(PageGap)) then
    ScrollBy(0, Area.Top - FViewHeight div 3);
  if (Area.Left < 0) or (Area.Right > FViewWidth) then
    ScrollBy(Area.Left - FViewWidth div 3, 0);
end;

{$include PdfViewer.PageView.Painting.inc}
{$include PdfViewer.PageView.Pointer.inc}

end.
