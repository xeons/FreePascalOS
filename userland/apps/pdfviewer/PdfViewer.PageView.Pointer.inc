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
  TPdfPageView's pointer, wheel and keys (included by
  PdfViewer.PageView): links followed on a click, text selected by
  dragging, the pointer's shape over links and text, zooming with
  Ctrl+wheel and scrolling.
}

const
  { Text units (points): how near a character the pointer must be for
    the text beam, and "anywhere on the page" while selecting. }
  TextBeamSlack = 2.0;
  AnywhereSlack = 1.0e6;

procedure TPdfPageView.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Page: LongInt;
  Character: LongInt;
begin
  inherited PointerDown(X, Y, Button);
  SetFocus;
  FPointerX := X;
  FPointerY := Y;
  if (Button <> LeftButton) or (FDocument = nil) or (X >= FViewWidth) or (Y >= FViewHeight) then
    Exit;
  FPressedLink := LinkAt(X, Y, FPressedLinkPage);
  if FPressedLink >= 0 then
    Exit;
  ClearSelection;
  Page := PageAtPoint(FArrangement, X + FScrollX, Y + FScrollY);
  if Page < 0 then
    Exit;
  Character := CharacterAtPoint(Page, X, Y, AnywhereSlack);
  if Character < 0 then
    Exit;
  FSelecting := True;
  FSelectionPage := Page;
  FSelectionAnchor := Character;
  FSelectionEnd := -1;
end;

procedure TPdfPageView.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Character, LinkPage: LongInt;
  Page: LongInt;
begin
  inherited PointerMove(X, Y, Buttons);
  FPointerX := X;
  FPointerY := Y;
  if FDocument = nil then
    Exit;
  if FSelecting then
  begin
    if (Buttons and (LongWord(1) shl LeftButton)) = 0 then
    begin
      FSelecting := False;
      Exit;
    end;
    { Past the edges the view scrolls along. }
    if Y < 0 then
      ScrollBy(0, Y)
    else if Y > FViewHeight then
      ScrollBy(0, Y - FViewHeight);
    Character := CharacterAtPoint(FSelectionPage, X, Y, AnywhereSlack);
    if (Character >= 0) and (Character <> FSelectionEnd) then
    begin
      FSelectionEnd := Character;
      Invalidate;
    end;
    Exit;
  end;
  if (X >= FViewWidth) or (Y >= FViewHeight) then
  begin
    PointerShape := PointerArrow;
    Exit;
  end;
  if LinkAt(X, Y, LinkPage) >= 0 then
    PointerShape := PointerHand
  else
  begin
    Page := PageAtPoint(FArrangement, X + FScrollX, Y + FScrollY);
    if (Page >= 0) and (CharacterAtPoint(Page, X, Y, TextBeamSlack) >= 0) then
      PointerShape := PointerTextBeam
    else
      PointerShape := PointerArrow;
  end;
end;

procedure TPdfPageView.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Link, LinkPage: LongInt;
  Links: TPdfLinks;
begin
  inherited PointerUp(X, Y, Button);
  if Button <> LeftButton then
    Exit;
  if FSelecting then
  begin
    FSelecting := False;
    if HasSelection and Assigned(FOnSelectionChanged) then
      FOnSelectionChanged(Self);
  end;
  if FPressedLink >= 0 then
  begin
    Link := LinkAt(X, Y, LinkPage);
    if (Link = FPressedLink) and (LinkPage = FPressedLinkPage) and Assigned(FOnLink) then
    begin
      Links := LinksOf(LinkPage);
      FPressedLink := -1;
      FOnLink(Self, Links[Link]);
    end;
    FPressedLink := -1;
  end;
end;

procedure TPdfPageView.Wheel(Steps: LongInt);
var
  Factor: Double;
  Index: LongInt;
  Before: LongInt;
begin
  if FDocument = nil then
    Exit;
  if (HeldModifiers and ModifierControl) <> 0 then
  begin
    Factor := FZoom;
    for Index := 1 to Abs(Steps) do
      if Steps > 0 then
        Factor := ZoomedIn(Factor)
      else
        Factor := ZoomedOut(Factor);
    ZoomAboutPointer(Factor);
    Exit;
  end;
  Before := FScrollY;
  ScrollBy(0, -Steps * Scaled(WheelStep));
  { A single page turns over at its ends. }
  if (FViewMode = ViewSinglePage) and (FScrollY = Before) then
    if (Steps < 0) and (FCurrentPage < PageCount - 1) then
      GoToPage(FCurrentPage + 1)
    else if (Steps > 0) and (FCurrentPage > 0) then
    begin
      GoToPage(FCurrentPage - 1);
      ScrollBy(0, FArrangement.ContentHeight);
    end;
end;

procedure TPdfPageView.HorizontalWheel(Steps: LongInt);
begin
  ScrollBy(Steps * Scaled(WheelStep), 0);
end;

function TPdfPageView.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  if (FDocument = nil) or ((Modifiers and ModifierAlt) <> 0) then
    Exit(inherited KeyDown(Code, Character, Modifiers));
  case Code of
    KeyArrowUp: ScrollBy(0, -Scaled(LineStep));
    KeyArrowDown: ScrollBy(0, Scaled(LineStep));
    KeyArrowLeft:
      if FArrangement.ContentWidth > FViewWidth then
        ScrollBy(-Scaled(LineStep), 0)
      else
        GoToPage(FCurrentPage - 1);
    KeyArrowRight:
      if FArrangement.ContentWidth > FViewWidth then
        ScrollBy(Scaled(LineStep), 0)
      else
        GoToPage(FCurrentPage + 1);
    KeyPageUp: PageStep(-1);
    KeyPageDown: PageStep(1);
    KeyHome: GoToPage(0);
    KeyEnd: GoToPage(PageCount - 1);
    KeySpace:
      if (Modifiers and ModifierShift) <> 0 then
        PageStep(-1)
      else
        PageStep(1);
  else
    Result := inherited KeyDown(Code, Character, Modifiers);
  end;
end;
