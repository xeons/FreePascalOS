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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Tab controls: pages on top of each other, chosen by tabs along the
  top.

  AddPage gives a new page (a control to put others on) under a tab;
  clicking a tab, or Ctrl+Tab and the Left and Right arrows while the
  tab control has the focus, shows another page, as does Alt and the
  mnemonic in a page's caption ("&Lists"). A new page shown is
  announced (OnChange, NotifyChanged). A tab may show a picture of the
  tab control's image list before its caption (Images,
  PageImageIndex). A page that is disabled has a disabled tab, which
  neither a click nor the keys choose.

  In the outlined look (Contour) the tabs are real tab shapes
  (Controls.TabPainting): the chosen one joins its page with the
  accent's bar along its outer edge, the others sit on a recessed
  surface and fade towards a lighter one under the pointer
  (Controls.Fades). The bevelled themes draw their own tabs.
}
unit Controls.TabControl;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Controls.Orientation,
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Fades,
  Controls.ImageList;

type
  TTabSide = Controls.Orientation.TTabSide;

const
  TabSideTop = Controls.Orientation.TabSideTop;
  TabSideBottom = Controls.Orientation.TabSideBottom;
  TabSideLeft = Controls.Orientation.TabSideLeft;
  TabSideRight = Controls.Orientation.TabSideRight;

type
  TTabControl = class(TControl)
  private
    FPages: TList;
    FPageIndex: LongInt;
    FImages: TImageList;
    FPageImages: array of LongInt;
    FShowTabs: Boolean;
    FTabSide: TTabSide;
    { The tab under the pointer (-1: none), and the tabs' hover fades
      (keyed by their pages). }
    FHotIndex: LongInt;
    FFades: TFades;
    { The focus ring shows only once the keyboard is used on it (focus
      by Tab, the arrow keys, Ctrl+Tab), not after a click on a tab. }
    FFocusShownToKeyboard: Boolean;
    procedure SetFocusShownToKeyboard(Value: Boolean);
    procedure SetHotIndex(Value: LongInt);
    procedure FadeFrame(Key: PtrInt);
    function TabEnabled(Index: LongInt): Boolean;
    { The next tab from Index going Step (+1, -1) that can be chosen,
      Index itself if none. }
    function NextEnabledTab(Index, Step: LongInt; Wrap: Boolean): LongInt;
    { Where the first tab starts along the strip. }
    function StripIndent: LongInt;
    { The picture and caption of tab Index, in the middle of Box. }
    procedure PaintTabContent(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle; TextColor: TColor);
    procedure PaintOutlinedTabs(var Canvas: TCanvas);
    procedure SetTabSide(Value: TTabSide);
    { The strip's depth: a tab's height on top or below, the widest tab
      at a side. }
    function StripThickness: LongInt;
    procedure PaintSideTab(var Canvas: TCanvas; Index: LongInt);
    procedure SetShowTabs(Value: Boolean);
    function GetPageCaption(Index: LongInt): string;
    procedure SetPageCaption(Index: LongInt; const Value: string);
    procedure PagesChanged;
    procedure SetImages(Value: TImageList);
    function GetPageImageIndex(Index: LongInt): LongInt;
    procedure SetPageImageIndex(Index, Value: LongInt);
    function TabHasImage(Index: LongInt): Boolean;
    function TabHeight: LongInt;
    function PageArea(Width, Height: LongInt): TRectangle;
    function TabLeft(Index: LongInt): LongInt;
    function TabWidth(Index: LongInt): LongInt;
    function GetPage(Index: LongInt): TControl;
    function GetPageCount: LongInt;
    procedure SetPageIndex(Value: LongInt);
    procedure PaintTab(var Canvas: TCanvas; Index: LongInt);
    procedure PaintOutlinedTab(var Canvas: TCanvas; Index: LongInt);
  protected
    { A page destroyed or moved elsewhere stops being a page. }
    procedure ChildRemoved(Child: TControl); override;
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerLeave; override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure FocusChanged; override;
    procedure Layout; override;
    function ShowsFocusRing: Boolean; override;
    function FocusRingBounds: TRectangle; override;
    function FocusRingRadius: LongInt; override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    function AddPage(const Caption: string): TControl;
    { A new page at Position among the others (at the end past them). }
    function InsertPage(Position: LongInt; const Caption: string): TControl;
    { Makes Page (any control, moved here from wherever it was) a page
      at Position; its Text is its tab's caption. }
    procedure AdoptPage(Page: TControl; Position: LongInt);
    { The pages' children were placed for the tab control at its Bounds
      now: each page gets the size it has there as its design size
      (TControl.SetDesignSize), so what is anchored in them keeps the
      distances it was made with, however large the tab control is when
      first laid out. }
    procedure DesignPagesForBounds;
    { Page Index is no longer a page (it stays a child, hidden, for the
      program to free or move), and freed. }
    procedure RemovePage(Index: LongInt);
    procedure DeletePage(Index: LongInt);
    { Page Index goes to NewIndex, its tab with it. }
    procedure MovePage(Index, NewIndex: LongInt);
    { The page whose tab is at (X, Y) of its pixels, or -1. }
    function TabIndexAt(X, Y: LongInt): LongInt;
    property PageCaption[Index: LongInt]: string read GetPageCaption write SetPageCaption;
    { The row of tabs shows (True unless set; without it the pages fill
      the control, the program choosing one). }
    property ShowTabs: Boolean read FShowTabs write SetShowTabs;
    { Where the tabs are: on top (the default), below, or down the left
      or the right side (a side's tabs one under another, each as wide
      as the widest). }
    property TabSide: TTabSide read FTabSide write SetTabSide;
    { Where page Index's tab is (pixels of the tab control). }
    function TabBounds(Index: LongInt): TRectangle;
    function MatchesMnemonic(Character: LongWord): Boolean; override;
    procedure ActivateMnemonic(Character: LongWord); override;
    function PreferredSize: TSize; override;
    property PageCount: LongInt read GetPageCount;
    property Pages[Index: LongInt]: TControl read GetPage;
    property PageIndex: LongInt read FPageIndex write SetPageIndex;
    { The tabs' pictures (shared: the tab control does not own it). }
    property Images: TImageList read FImages write SetImages;
    { Page Index's tab's picture in Images (-1, the default: none). }
    property PageImageIndex[Index: LongInt]: LongInt read GetPageImageIndex write SetPageImageIndex;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Text,
  Controls.Icons,
  Controls.Panels,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.TabPainting,
  Controls.FadeLevels;

const
  { Logical units between a tab's picture and its caption. }
  ImageGap = 4;

constructor TTabControl.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FShowTabs := True;
  CanFocus := True;
  FPages := TList.Create;
  FPageIndex := -1;
  FHotIndex := -1;
  FFades := TFades.Create(Self);
  FFades.OnFrame := @FadeFrame;
end;

destructor TTabControl.Destroy;
begin
  FFades.Free;
  FFades := nil;
  FPages.Free;
  inherited Destroy;
end;

function TTabControl.GetPage(Index: LongInt): TControl;
begin
  Result := TControl(FPages[Index]);
end;

function TTabControl.GetPageCount: LongInt;
begin
  Result := FPages.Count;
end;

function TTabControl.TabHeight: LongInt;
begin
  if Theme.OutlinedLook then
    Result := TextHeight(ControlFace) + Scaled(10) + OutlinedTabBarDepth
  else
    Result := TextHeight(ControlFace) + Scaled(8);
end;

function TTabControl.StripIndent: LongInt;
begin
  { Clear of the pages' rounded corner in the outlined look. }
  if Theme.OutlinedLook then
    Result := Scaled(Theme.ControlRadius + 3)
  else
    Result := Scaled(2);
end;

function TTabControl.TabEnabled(Index: LongInt): Boolean;
begin
  Result := Enabled and (Index >= 0) and (Index < FPages.Count) and Pages[Index].Enabled;
end;

function TTabControl.NextEnabledTab(Index, Step: LongInt; Wrap: Boolean): LongInt;
var
  Candidate: LongInt;
  Tries: LongInt;
begin
  Result := Index;
  Candidate := Index;
  for Tries := 1 to FPages.Count do
  begin
    Candidate := Candidate + Step;
    if Wrap then
      Candidate := (Candidate + FPages.Count) mod FPages.Count
    else if (Candidate < 0) or (Candidate >= FPages.Count) then
      Exit;
    if TabEnabled(Candidate) then
      Exit(Candidate);
  end;
end;

function TTabControl.TabWidth(Index: LongInt): LongInt;
begin
  Result := MnemonicTextWidth(ControlFace, Pages[Index].Text) + Scaled(16);
  if TabHasImage(Index) then
    Result := Result + Scaled(SmallIconSize + ImageGap);
end;

function TTabControl.TabHasImage(Index: LongInt): Boolean;
begin
  Result := (FImages <> nil) and FImages.ValidIndex(GetPageImageIndex(Index));
end;

procedure TTabControl.SetImages(Value: TImageList);
begin
  FImages := Value;
  Invalidate;
end;

function TTabControl.GetPageImageIndex(Index: LongInt): LongInt;
begin
  Result := -1;
  if (Index >= 0) and (Index < Length(FPageImages)) then
    Result := FPageImages[Index];
end;

procedure TTabControl.SetPageImageIndex(Index, Value: LongInt);
begin
  if (Index < 0) or (Index >= Length(FPageImages)) then
    Exit;
  FPageImages[Index] := Value;
  Invalidate;
end;

function TTabControl.TabLeft(Index: LongInt): LongInt;
var
  Position: LongInt;
begin
  Result := StripIndent;
  for Position := 0 to Index - 1 do
    Result := Result + TabWidth(Position);
end;

function TTabControl.StripThickness: LongInt;
var
  Index: LongInt;
begin
  if not TabSideIsVertical(FTabSide) then
    Exit(TabHeight);
  Result := Scaled(40);
  for Index := 0 to FPages.Count - 1 do
    if TabWidth(Index) > Result then
      Result := TabWidth(Index);
end;

function TTabControl.TabBounds(Index: LongInt): TRectangle;
begin
  case FTabSide of
    TabSideBottom:
      Result := MakeRectangle(TabLeft(Index), RectangleHeight(PixelBounds) - TabHeight, TabWidth(Index), TabHeight);
    TabSideLeft:
      Result := MakeRectangle(0, StripIndent + Index * TabHeight, StripThickness, TabHeight);
    TabSideRight:
      Result := MakeRectangle(RectangleWidth(PixelBounds) - StripThickness, StripIndent + Index * TabHeight,
        StripThickness, TabHeight);
  else
    Result := MakeRectangle(TabLeft(Index), 0, TabWidth(Index), TabHeight);
  end;
end;

procedure TTabControl.SetTabSide(Value: TTabSide);
begin
  if FTabSide = Value then
    Exit;
  FTabSide := Value;
  RequestLayout;
  Invalidate;
end;

{ A tab below or at a side: its caption (and picture) on the face, the
  chosen one in the field's colour with the accent's bar along the edge
  next to the pages. }
procedure TTabControl.PaintSideTab(var Canvas: TCanvas; Index: LongInt);
var
  Tab: TRectangle;
  Caption: TRectangle;
  Picture: TRectangle;
  Size: LongInt;
  Bar: LongInt;
  TextColor: TColor;
  State: TImageDrawState;
begin
  Tab := TabBounds(Index);
  Bar := Scaled(3);
  if Index = FPageIndex then
  begin
    FillRectangle(Canvas, Tab, FieldColor);
    case FTabSide of
      TabSideBottom: FillRectangle(Canvas, MakeRectangle(Tab.Left, Tab.Top, RectangleWidth(Tab), Bar), Theme.Accent);
      TabSideLeft: FillRectangle(Canvas, MakeRectangle(Tab.Right - Bar, Tab.Top, Bar, RectangleHeight(Tab)), Theme.Accent);
      TabSideRight: FillRectangle(Canvas, MakeRectangle(Tab.Left, Tab.Top, Bar, RectangleHeight(Tab)), Theme.Accent);
    end;
  end;
  Caption := InflateRectangle(Tab, -Scaled(4));
  if TabHasImage(Index) then
  begin
    Size := Scaled(SmallIconSize);
    Picture := MakeRectangle(Caption.Left, Tab.Top + (RectangleHeight(Tab) - Size) div 2, Size, Size);
    State := ImageDrawNormal;
    if not Enabled then
      State := ImageDrawDisabled;
    FImages.DrawInBox(Canvas, FPageImages[Index], Picture, State);
    Caption.Left := Picture.Right + Scaled(ImageGap);
  end;
  if not Enabled then
    TextColor := Theme.DisabledText
  else
    TextColor := FaceTextColor;
  DrawMnemonicTextInBox(Canvas, ControlFace, Pages[Index].Text, Caption, AlignTextCenter, TextColor);
end;

function TTabControl.AddPage(const Caption: string): TControl;
begin
  Result := InsertPage(FPages.Count, Caption);
end;

function TTabControl.InsertPage(Position: LongInt; const Caption: string): TControl;
begin
  Result := TPanel.Create(Self);
  Result.Text := Caption;
  AdoptPage(Result, Position);
end;

procedure TTabControl.AdoptPage(Page: TControl; Position: LongInt);
var
  Index: LongInt;
begin
  if (Page = nil) or (FPages.IndexOf(Page) >= 0) then
    Exit;
  if Page.Parent <> Self then
    Page.Parent := Self;
  if (Position < 0) or (Position > FPages.Count) then
    Position := FPages.Count;
  FPages.Insert(Position, Page);
  SetLength(FPageImages, FPages.Count);
  for Index := FPages.Count - 1 downto Position + 1 do
    FPageImages[Index] := FPageImages[Index - 1];
  FPageImages[Position] := -1;
  if FPageIndex < 0 then
    FPageIndex := 0
  else if Position <= FPageIndex then
    Inc(FPageIndex);
  PagesChanged;
end;

{ The pages shown and placed again after they changed. }
procedure TTabControl.PagesChanged;
var
  Index: LongInt;
begin
  if FPageIndex >= FPages.Count then
    FPageIndex := FPages.Count - 1;
  { The tabs moved under the pointer: no hover is kept (a page freed
    leaves no fade behind for another at its address). }
  FHotIndex := -1;
  if FFades <> nil then
    FFades.Clear;
  for Index := 0 to FPages.Count - 1 do
    Pages[Index].Visible := Index = FPageIndex;
  Layout;
  Invalidate;
end;

procedure TTabControl.ChildRemoved(Child: TControl);
var
  Index, Position: LongInt;
  WasChosen: Boolean;
begin
  inherited ChildRemoved(Child);
  Index := FPages.IndexOf(Child);
  if Index < 0 then
    Exit;
  { As RemovePage, but the page is not touched: it is being destroyed
    or belongs to another parent now. }
  WasChosen := Index = FPageIndex;
  FPages.Delete(Index);
  for Position := Index to FPages.Count - 1 do
    FPageImages[Position] := FPageImages[Position + 1];
  SetLength(FPageImages, FPages.Count);
  if Index < FPageIndex then
    Dec(FPageIndex);
  if FPageIndex >= FPages.Count then
    FPageIndex := FPages.Count - 1;
  PagesChanged;
  if WasChosen and (FPages.Count > 0) and not Destroying then
    Changed;
end;

procedure TTabControl.RemovePage(Index: LongInt);
var
  Position: LongInt;
  Page: TControl;
  WasChosen: Boolean;
begin
  if (Index < 0) or (Index >= FPages.Count) then
    Exit;
  Page := Pages[Index];
  WasChosen := Index = FPageIndex;
  FPages.Delete(Index);
  for Position := Index to FPages.Count - 1 do
    FPageImages[Position] := FPageImages[Position + 1];
  SetLength(FPageImages, FPages.Count);
  Page.Visible := False;
  if Index < FPageIndex then
    Dec(FPageIndex);
  if FPageIndex >= FPages.Count then
    FPageIndex := FPages.Count - 1;
  PagesChanged;
  if WasChosen and (FPages.Count > 0) then
    Changed;
end;

procedure TTabControl.DeletePage(Index: LongInt);
var
  Page: TControl;
begin
  if (Index < 0) or (Index >= FPages.Count) then
    Exit;
  Page := Pages[Index];
  RemovePage(Index);
  Page.Free;
end;

procedure TTabControl.MovePage(Index, NewIndex: LongInt);
var
  Chosen: TControl;
  Picture: LongInt;
  Position: LongInt;
begin
  if (Index < 0) or (Index >= FPages.Count) or (NewIndex < 0) or (NewIndex >= FPages.Count) or (Index = NewIndex) then
    Exit;
  Chosen := nil;
  if FPageIndex >= 0 then
    Chosen := Pages[FPageIndex];
  Picture := FPageImages[Index];
  FPages.Move(Index, NewIndex);
  if Index < NewIndex then
    for Position := Index to NewIndex - 1 do
      FPageImages[Position] := FPageImages[Position + 1]
  else
    for Position := Index downto NewIndex + 1 do
      FPageImages[Position] := FPageImages[Position - 1];
  FPageImages[NewIndex] := Picture;
  if Chosen <> nil then
    FPageIndex := FPages.IndexOf(Chosen);
  PagesChanged;
end;

function TTabControl.TabIndexAt(X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  if not FShowTabs then
    Exit;
  for Index := 0 to FPages.Count - 1 do
    if RectangleContainsPoint(TabBounds(Index), X, Y) then
      Exit(Index);
end;

function TTabControl.GetPageCaption(Index: LongInt): string;
begin
  Result := Pages[Index].Text;
end;

procedure TTabControl.SetPageCaption(Index: LongInt; const Value: string);
begin
  Pages[Index].Text := Value;
  Invalidate;
  if AutoSize and (Parent <> nil) then
    Parent.RequestLayout;
end;

procedure TTabControl.SetShowTabs(Value: Boolean);
begin
  if FShowTabs = Value then
    Exit;
  FShowTabs := Value;
  RequestLayout;
  Invalidate;
end;

function TTabControl.MatchesMnemonic(Character: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to FPages.Count - 1 do
    if MnemonicMatches(Pages[Index].Text, Character) then
      Exit(True);
  Result := False;
end;

procedure TTabControl.ActivateMnemonic(Character: LongWord);
var
  Index: LongInt;
begin
  for Index := 0 to FPages.Count - 1 do
    if MnemonicMatches(Pages[Index].Text, Character) then
    begin
      PageIndex := Index;
      Exit;
    end;
end;

{ Every tab in a row, and the largest page's preferred size under them,
  inside the frame. }
function TTabControl.PreferredSize: TSize;
var
  Index: LongInt;
  Tabs: LongInt;
  Page: TSize;
  Largest: TSize;
begin
  Tabs := 0;
  Largest := MakeSize(0, 0);
  for Index := 0 to FPages.Count - 1 do
  begin
    Tabs := Tabs + PixelsToLogicalCeiling(TabWidth(Index));
    Page := Pages[Index].PreferredSize;
    if Page.cx > Largest.cx then
      Largest.cx := Page.cx;
    if Page.cy > Largest.cy then
      Largest.cy := Page.cy;
  end;
  if Largest.cx + 6 > Tabs + 4 then
    Tabs := Largest.cx + 2;
  Result := MakeSize(Tabs + 4, PixelsToLogicalCeiling(TabHeight) + Largest.cy + 6);
end;

{ Each page fills the space under the tabs, inside the frame (all of it
  without tabs): where, in logical units, for the tab control Width x
  Height pixels. }
function TTabControl.PageArea(Width, Height: LongInt): TRectangle;
var
  Page: TRectangle;
begin
  if FShowTabs and (FTabSide <> TabSideTop) then
  begin
    Page := InflateRectangle(TabPageRectangle(MakeRectangle(0, 0, Width, Height), FTabSide, StripThickness), -3);
    Result := MakeRectangle(Unscaled(Page.Left), Unscaled(Page.Top), Unscaled(RectangleWidth(Page)),
      Unscaled(RectangleHeight(Page)));
  end
  else if FShowTabs then
    Result := MakeRectangle(Unscaled(3), Unscaled(TabHeight + 3), Unscaled(Width - 6), Unscaled(Height - TabHeight - 6))
  else
    Result := MakeRectangle(0, 0, Unscaled(Width), Unscaled(Height));
end;

procedure TTabControl.DesignPagesForBounds;
var
  Index: LongInt;
  Area: TRectangle;
begin
  Area := PageArea(Scaled(RectangleWidth(Bounds)), Scaled(RectangleHeight(Bounds)));
  for Index := 0 to FPages.Count - 1 do
    Pages[Index].SetDesignSize(RectangleWidth(Area), RectangleHeight(Area));
end;

procedure TTabControl.Layout;
var
  Index: LongInt;
  Area: TRectangle;
begin
  Area := PageArea(RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  for Index := 0 to FPages.Count - 1 do
    Pages[Index].AssignBounds(Area.Left, Area.Top, RectangleWidth(Area), RectangleHeight(Area));
  inherited Layout;
end;

procedure TTabControl.SetPageIndex(Value: LongInt);
var
  Index: LongInt;
begin
  if (Value < 0) or (Value >= FPages.Count) or (Value = FPageIndex) then
    Exit;
  FPageIndex := Value;
  for Index := 0 to FPages.Count - 1 do
    Pages[Index].Visible := Index = Value;
  Invalidate;
  Changed;
end;

procedure TTabControl.PaintTabContent(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle;
  TextColor: TColor);
var
  Content: TRectangle;
  Picture: TRectangle;
  Caption: TRectangle;
  Size: LongInt;
  ContentWidth: LongInt;
  State: TImageDrawState;
begin
  ContentWidth := MnemonicTextWidth(ControlFace, Pages[Index].Text);
  Size := Scaled(SmallIconSize);
  if TabHasImage(Index) then
    ContentWidth := ContentWidth + Size + Scaled(ImageGap);
  Content := MakeRectangle(Box.Left + (RectangleWidth(Box) - ContentWidth) div 2, Box.Top, ContentWidth,
    RectangleHeight(Box));
  Caption := Content;
  if TabHasImage(Index) then
  begin
    Picture := MakeRectangle(Content.Left, Box.Top + (RectangleHeight(Box) - Size) div 2, Size, Size);
    State := ImageDrawNormal;
    if not TabEnabled(Index) then
      State := ImageDrawDisabled;
    FImages.DrawInBox(Canvas, FPageImages[Index], Picture, State);
    Caption.Left := Picture.Right + Scaled(ImageGap);
  end;
  DrawMnemonicTextInBox(Canvas, ControlFace, Pages[Index].Text, Caption, AlignTextLeft, TextColor);
end;

{ The outlined look's tab Index: its shape (Controls.TabPainting), and
  its picture and caption in the part clear of the accent's bar. }
procedure TTabControl.PaintOutlinedTab(var Canvas: TCanvas; Index: LongInt);
var
  Tab: TRectangle;
  Content: TRectangle;
  Look: TTabLook;
  Hot: Byte;
begin
  Hot := 0;
  if TabEnabled(Index) and (Index <> FPageIndex) then
    Hot := FFades.Level(PtrInt(Pages[Index]));
  Look := MakeTabLook(Index = FPageIndex, TabEnabled(Index), Hot);
  Tab := TabBounds(Index);
  DrawOutlinedTab(Canvas, Tab, FTabSide, Look);
  Content := OutlinedTabShape(Tab, FTabSide, Look.Selected);
  case FTabSide of
    TabSideBottom: Content.Bottom := Content.Bottom - OutlinedTabBarDepth;
    TabSideLeft: Content.Left := Content.Left + OutlinedTabBarDepth;
    TabSideRight: Content.Right := Content.Right - OutlinedTabBarDepth;
  else
    Content.Top := Content.Top + OutlinedTabBarDepth;
  end;
  Content := MakeRectangle(Content.Left + Scaled(4), Content.Top, RectangleWidth(Content) - Scaled(8),
    RectangleHeight(Content));
  PaintTabContent(Canvas, Index, Content, OutlinedTabTextColor(Look));
end;

{ The pages' frame, the tabs on its edge, the chosen one last: it stands
  in front of its neighbours and over the frame's line. }
procedure TTabControl.PaintOutlinedTabs(var Canvas: TCanvas);
var
  Box: TRectangle;
  Index: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  DrawOutlinedTabPages(Canvas, TabPageRectangle(Box, FTabSide, StripThickness));
  for Index := 0 to FPages.Count - 1 do
    if Index <> FPageIndex then
      PaintOutlinedTab(Canvas, Index);
  if (FPageIndex >= 0) and (FPageIndex < FPages.Count) then
    PaintOutlinedTab(Canvas, FPageIndex);
end;

procedure TTabControl.FadeFrame(Key: PtrInt);
var
  Index: LongInt;
begin
  Index := FPages.IndexOf(Pointer(Key));
  if Index >= 0 then
    InvalidatePart(InflateRectangle(TabBounds(Index), Scaled(2)));
end;

procedure TTabControl.SetHotIndex(Value: LongInt);
begin
  if Value = FHotIndex then
    Exit;
  if (FHotIndex >= 0) and (FHotIndex < FPages.Count) then
    FFades.FadeTo(PtrInt(Pages[FHotIndex]), 0, HoverFadeOutTime);
  FHotIndex := Value;
  if (Value >= 0) and TabEnabled(Value) then
    FFades.FadeTo(PtrInt(Pages[Value]), 255, HoverFadeInTime);
end;

procedure TTabControl.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  inherited PointerMove(X, Y, Buttons);
  if Theme.OutlinedLook and FShowTabs then
    SetHotIndex(TabIndexAt(X, Y));
end;

procedure TTabControl.PointerLeave;
begin
  inherited PointerLeave;
  SetHotIndex(-1);
end;

function TTabControl.ShowsFocusRing: Boolean;
begin
  Result := FFocusShownToKeyboard and (FPageIndex >= 0) and (FPageIndex < FPages.Count);
end;

procedure TTabControl.SetFocusShownToKeyboard(Value: Boolean);
begin
  if Value = FFocusShownToKeyboard then
    Exit;
  { Painted again with the ring's area both before and after. }
  Invalidate;
  FFocusShownToKeyboard := Value;
  Invalidate;
end;

procedure TTabControl.FocusChanged;
begin
  if Focused then
    FFocusShownToKeyboard := not FocusingByPointer;
  inherited FocusChanged;
end;

function TTabControl.FocusRingBounds: TRectangle;
var
  Tab: TRectangle;
begin
  { Inside the chosen tab, clear of its outline and the accent's bar. }
  Tab := TabBounds(FPageIndex);
  case FTabSide of
    TabSideBottom: Tab.Bottom := Tab.Bottom - OutlinedTabBarDepth;
    TabSideLeft: Tab.Left := Tab.Left + OutlinedTabBarDepth;
    TabSideRight: Tab.Right := Tab.Right - OutlinedTabBarDepth;
  else
    Tab.Top := Tab.Top + OutlinedTabBarDepth;
  end;
  Result := InflateRectangle(Tab, -(FocusRingReach + OutlineWidth + Scaled(1)));
end;

function TTabControl.FocusRingRadius: LongInt;
begin
  Result := Scaled(3);
end;

{ Tab Index: a raised tab with rounded top corners, its lit left and top
  edges and shaded right edge each a bevel line thick. The chosen one is
  larger, stands higher and runs down over the frame's top edge, so it
  joins its page with no line between them; its picture and caption
  stay in the middle of the part above the frame, and the focus frame,
  when it has the focus, goes around them. }
procedure TTabControl.PaintTab(var Canvas: TCanvas; Index: LongInt);
var
  Tab: TRectangle;
  Face: TRectangle;
  Content: TRectangle;
  Picture: TRectangle;
  Caption: TRectangle;
  Line: LongInt;
  Corner: LongInt;
  Size: LongInt;
  ContentWidth: LongInt;
  TextWidthOfCaption: LongInt;
  State: TImageDrawState;
  Chosen: Boolean;
begin
  Chosen := Index = FPageIndex;
  Line := BevelLine;
  Corner := 2 * Line;
  Tab := MakeRectangle(TabLeft(Index), Scaled(2), TabWidth(Index), TabHeight - Scaled(2));
  if Chosen then
    Tab := MakeRectangle(Tab.Left - Scaled(2), 0, RectangleWidth(Tab) + Scaled(4), TabHeight + BevelWidth);
  { The face, leaving the rounded corners to what is behind. }
  FillRectangle(Canvas, MakeRectangle(Tab.Left + Line, Tab.Top + Line, RectangleWidth(Tab) - 2 * Line,
    RectangleHeight(Tab) - Line), Theme.Face);
  { Left and top edges lit, the corner between them cut by a step. }
  FillRectangle(Canvas, MakeRectangle(Tab.Left, Tab.Top + Corner, Line, RectangleHeight(Tab) - Corner),
    Theme.Highlight);
  FillRectangle(Canvas, MakeRectangle(Tab.Left + Corner, Tab.Top, RectangleWidth(Tab) - 2 * Corner, Line),
    Theme.Highlight);
  FillRectangle(Canvas, MakeRectangle(Tab.Left + Line, Tab.Top + Line, Line, Line), Theme.Highlight);
  { The right edge: a dark outer line and a shadow inside it. }
  FillRectangle(Canvas, MakeRectangle(Tab.Right - Line, Tab.Top + Corner, Line, RectangleHeight(Tab) - Corner),
    Theme.DarkShadow);
  FillRectangle(Canvas, MakeRectangle(Tab.Right - 2 * Line, Tab.Top + Line, Line, RectangleHeight(Tab) - Line),
    Theme.Shadow);
  { Where the picture and caption go: the tab above the frame. }
  Face := MakeRectangle(Tab.Left + Line, Tab.Top + Line, RectangleWidth(Tab) - 3 * Line, TabHeight - Tab.Top - Line);
  TextWidthOfCaption := MnemonicTextWidth(ControlFace, Pages[Index].Text);
  ContentWidth := TextWidthOfCaption;
  Size := Scaled(SmallIconSize);
  if TabHasImage(Index) then
    ContentWidth := ContentWidth + Size + Scaled(ImageGap);
  Content := MakeRectangle(Face.Left + (RectangleWidth(Face) - ContentWidth) div 2, Face.Top, ContentWidth,
    RectangleHeight(Face));
  Caption := Content;
  if TabHasImage(Index) then
  begin
    Picture := MakeRectangle(Content.Left, Face.Top + (RectangleHeight(Face) - Size) div 2, Size, Size);
    State := ImageDrawNormal;
    if not Enabled then
      State := ImageDrawDisabled;
    FImages.DrawInBox(Canvas, FPageImages[Index], Picture, State);
    Caption.Left := Picture.Right + Scaled(ImageGap);
  end;
  DrawMnemonicTextInBox(Canvas, ControlFace, Pages[Index].Text, Caption, AlignTextLeft, Theme.FaceText);
  if Chosen and Focused then
    DrawFocusFrame(Canvas, MakeRectangle(Content.Left - Scaled(3), Face.Top + Scaled(2), ContentWidth + Scaled(6),
      RectangleHeight(Face) - Scaled(4)), Theme.FaceText);
end;

procedure TTabControl.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Frame: TRectangle;
  Index: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  FillRectangle(Canvas, Box, FaceColor);
  if not FShowTabs then
    Exit;
  if Theme.OutlinedLook then
  begin
    PaintOutlinedTabs(Canvas);
    Exit;
  end;
  if FTabSide <> TabSideTop then
  begin
    Frame := TabPageRectangle(Box, FTabSide, StripThickness);
    DrawRaisedBevel(Canvas, Frame);
    for Index := 0 to FPages.Count - 1 do
      PaintSideTab(Canvas, Index);
    Exit;
  end;
  Frame := MakeRectangle(0, TabHeight, RectangleWidth(Box), RectangleHeight(Box) - TabHeight);
  DrawRaisedBevel(Canvas, Frame);
  { The chosen tab last: it overlaps its neighbours, not they it. }
  for Index := 0 to FPages.Count - 1 do
    if Index <> FPageIndex then
      PaintTab(Canvas, Index);
  if (FPageIndex >= 0) and (FPageIndex < FPages.Count) then
    PaintTab(Canvas, FPageIndex);
end;

procedure TTabControl.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
begin
  if (Button <> ButtonLeft) or not FShowTabs then
    Exit;
  SetFocusShownToKeyboard(False);
  Index := TabIndexAt(X, Y);
  if TabEnabled(Index) then
    PageIndex := Index;
end;

function TTabControl.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  if (Code = KeyArrowLeft) or ((Code = KeyArrowUp) and TabSideIsVertical(FTabSide)) then
    PageIndex := NextEnabledTab(FPageIndex, -1, False)
  else if (Code = KeyArrowRight) or ((Code = KeyArrowDown) and TabSideIsVertical(FTabSide)) then
    PageIndex := NextEnabledTab(FPageIndex, 1, False)
  else if (Code = KeyTab) and ((Modifiers and ModifierControl) <> 0) and (FPages.Count > 0) then
    PageIndex := NextEnabledTab(FPageIndex, 1, True)
  else
    Result := False;
  if Result then
    SetFocusShownToKeyboard(True);
end;

end.
