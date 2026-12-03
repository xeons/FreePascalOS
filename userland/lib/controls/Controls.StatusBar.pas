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
  Status bars: a strip along the bottom of a window, in panels, each a
  sunken box with a text, or (Theme.StatusBarEtched) one sunken strip
  with the panels separated by etched lines and a size grip at the
  right. Panel widths are logical units; the last one takes what is
  left.

  Each panel's text is aligned as it says (PanelAlignment), or the
  program draws the panel (OnDrawPanel: every panel, unless
  PanelOwnerDrawn leaves some to their text); the bar may show one text
  across it instead of its panels (ShowsSimpleText, SimpleText) and
  leave out its size grip (ShowsSizeGrip).
}
unit Controls.StatusBar;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Text;

type
  TStatusBar = class;
  { Draws panel Index in Box (the bar's pixels). }
  TStatusPanelDrawEvent = procedure(Sender: TStatusBar; var Canvas: TCanvas; Index: LongInt;
    const Box: TRectangle) of object;

  TStatusBar = class(TControl)
  private
    FTexts: array of string;
    FWidths: array of LongInt;
    FAlignments: array of THorizontalAlignment;
    FOwnerDrawn: array of Boolean;
    FShowsSimpleText: Boolean;
    FSimpleText: string;
    FShowsSizeGrip: Boolean;
    FOnDrawPanel: TStatusPanelDrawEvent;
    function GetPanelCount: LongInt;
    function GetPanelAlignment(Index: LongInt): THorizontalAlignment;
    procedure SetPanelAlignment(Index: LongInt; Value: THorizontalAlignment);
    function GetPanelOwnerDrawn(Index: LongInt): Boolean;
    procedure SetPanelOwnerDrawn(Index: LongInt; Value: Boolean);
    procedure SetShowsSimpleText(Value: Boolean);
    procedure SetSimpleText(const Value: string);
    procedure SetShowsSizeGrip(Value: Boolean);
    procedure PaintPanelContent(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle);
    function GetPanelText(Index: LongInt): string;
    procedure SetPanelText(Index: LongInt; const Value: string);
    procedure PaintSunkenPanels(var Canvas: TCanvas);
    procedure PaintEtched(var Canvas: TCanvas);
    function PanelWidth(Index, Left: LongInt): LongInt;
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    constructor Create(AParent: TControl); override;
    { Panels of these widths (the last one's is ignored). }
    procedure SetPanels(const Widths: array of LongInt);
    function PreferredSize: TSize; override;
    property PanelText[Index: LongInt]: string read GetPanelText write SetPanelText;
    property PanelCount: LongInt read GetPanelCount;
    property PanelAlignment[Index: LongInt]: THorizontalAlignment read GetPanelAlignment write SetPanelAlignment;
    { Whether OnDrawPanel draws panel Index (True unless set: a panel
      set False shows its text though OnDrawPanel is assigned). }
    property PanelOwnerDrawn[Index: LongInt]: Boolean read GetPanelOwnerDrawn write SetPanelOwnerDrawn;
    { The panel at X (its pixels), or -1. }
    function PanelAt(X: LongInt): LongInt;
    property ShowsSimpleText: Boolean read FShowsSimpleText write SetShowsSimpleText;
    property SimpleText: string read FSimpleText write SetSimpleText;
    { The size grip shows where the theme draws one (True unless set). }
    property ShowsSizeGrip: Boolean read FShowsSizeGrip write SetShowsSizeGrip;
    property OnDrawPanel: TStatusPanelDrawEvent read FOnDrawPanel write FOnDrawPanel;
  end;

implementation

uses
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts;

constructor TStatusBar.Create(AParent: TControl);
begin
  inherited Create(AParent);
  SetBounds(0, 0, 0, 20);
  Align := AlignBottom;
  FShowsSizeGrip := True;
  SetPanels([0]);
end;

const
  { Logical units: the bar's height at least, room around a panel's text,
    the width the last panel needs at least. }
  MinimumStatusHeight = 20;
  StatusRoomDown = 6;
  LastPanelWidth = 100;

{ Every panel at its width (the last at what its text needs); a line of
  text high. }
function TStatusBar.PreferredSize: TSize;
var
  Index: LongInt;
  Width: LongInt;
  Height: LongInt;
  Last: LongInt;
begin
  Width := 0;
  for Index := 0 to High(FWidths) - 1 do
    Width := Width + FWidths[Index];
  Last := LastPanelWidth;
  if High(FTexts) >= 0 then
    if PixelsToLogicalCeiling(TextWidth(ControlFace, FTexts[High(FTexts)])) + StatusRoomDown > Last then
      Last := PixelsToLogicalCeiling(TextWidth(ControlFace, FTexts[High(FTexts)])) + StatusRoomDown;
  Height := PixelsToLogicalCeiling(TextHeight(ControlFace)) + StatusRoomDown;
  if Height < MinimumStatusHeight then
    Height := MinimumStatusHeight;
  Result := MakeSize(Width + Last, Height);
end;

procedure TStatusBar.SetPanels(const Widths: array of LongInt);
var
  Index: LongInt;
begin
  SetLength(FWidths, System.Length(Widths));
  SetLength(FTexts, System.Length(Widths));
  SetLength(FAlignments, System.Length(Widths));
  SetLength(FOwnerDrawn, System.Length(Widths));
  for Index := 0 to High(Widths) do
  begin
    FWidths[Index] := Widths[Index];
    FOwnerDrawn[Index] := True;
  end;
  Invalidate;
end;

function TStatusBar.GetPanelOwnerDrawn(Index: LongInt): Boolean;
begin
  Result := (Index >= 0) and (Index <= High(FOwnerDrawn)) and FOwnerDrawn[Index];
end;

procedure TStatusBar.SetPanelOwnerDrawn(Index: LongInt; Value: Boolean);
begin
  if (Index < 0) or (Index > High(FOwnerDrawn)) or (FOwnerDrawn[Index] = Value) then
    Exit;
  FOwnerDrawn[Index] := Value;
  Invalidate;
end;

function TStatusBar.GetPanelText(Index: LongInt): string;
begin
  if (Index < 0) or (Index > High(FTexts)) then
    Exit('');
  Result := FTexts[Index];
end;

procedure TStatusBar.SetPanelText(Index: LongInt; const Value: string);
begin
  if (Index < 0) or (Index > High(FTexts)) then
    Exit;
  FTexts[Index] := Value;
  Invalidate;
end;

function TStatusBar.GetPanelCount: LongInt;
begin
  Result := System.Length(FWidths);
end;

function TStatusBar.GetPanelAlignment(Index: LongInt): THorizontalAlignment;
begin
  if (Index < 0) or (Index > High(FAlignments)) then
    Exit(AlignTextLeft);
  Result := FAlignments[Index];
end;

procedure TStatusBar.SetPanelAlignment(Index: LongInt; Value: THorizontalAlignment);
begin
  if (Index < 0) or (Index > High(FAlignments)) then
    Exit;
  FAlignments[Index] := Value;
  Invalidate;
end;

procedure TStatusBar.SetShowsSimpleText(Value: Boolean);
begin
  FShowsSimpleText := Value;
  Invalidate;
end;

procedure TStatusBar.SetSimpleText(const Value: string);
begin
  FSimpleText := Value;
  Invalidate;
end;

procedure TStatusBar.SetShowsSizeGrip(Value: Boolean);
begin
  FShowsSizeGrip := Value;
  Invalidate;
end;

function TStatusBar.PanelAt(X: LongInt): LongInt;
var
  Index: LongInt;
  Left: LongInt;
  Width: LongInt;
begin
  Result := -1;
  if FShowsSimpleText then
    Exit;
  Left := 0;
  for Index := 0 to High(FWidths) do
  begin
    Width := PanelWidth(Index, Left);
    if (X >= Left) and (X < Left + Width) then
      Exit(Index);
    Left := Left + Width;
  end;
end;

{ A panel's text in Box, or what the program draws there; Index -1 is
  the simple text. }
procedure TStatusBar.PaintPanelContent(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle);
begin
  if Index < 0 then
    DrawTextInBox(Canvas, ControlFace, FSimpleText, Box, AlignTextLeft, FaceTextColor)
  else if Assigned(FOnDrawPanel) and GetPanelOwnerDrawn(Index) then
    FOnDrawPanel(Self, Canvas, Index, Box)
  else
    DrawTextInBox(Canvas, ControlFace, FTexts[Index], Box, FAlignments[Index], FaceTextColor);
end;

procedure TStatusBar.Paint(var Canvas: TCanvas);
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)), FaceColor);
  if Theme.StatusBarEtched then
    PaintEtched(Canvas)
  else
    PaintSunkenPanels(Canvas);
end;

{ Each panel sunken on its own, a gap after it. }
procedure TStatusBar.PaintSunkenPanels(var Canvas: TCanvas);
var
  Index: LongInt;
  Left: LongInt;
  Width: LongInt;
  Panel: TRectangle;
  Gap: LongInt;
begin
  Gap := Scaled(2);
  if FShowsSimpleText then
  begin
    Panel := MakeRectangle(0, Gap, RectangleWidth(PixelBounds) - Gap, RectangleHeight(PixelBounds) - Gap);
    DrawSunkenEdge(Canvas, Panel);
    PaintPanelContent(Canvas, -1, InflateRectangle(Panel, -Scaled(3)));
    Exit;
  end;
  Left := 0;
  for Index := 0 to High(FWidths) do
  begin
    Width := PanelWidth(Index, Left);
    Panel := MakeRectangle(Left, Gap, Width - Gap, RectangleHeight(PixelBounds) - Gap);
    DrawSunkenEdge(Canvas, Panel);
    PaintPanelContent(Canvas, Index, InflateRectangle(Panel, -Scaled(3)));
    Left := Left + Width;
  end;
end;

{ One sunken strip, the panels in it separated by etched lines, and the
  size grip in the bottom right corner. }
procedure TStatusBar.PaintEtched(var Canvas: TCanvas);
var
  Strip: TRectangle;
  Index: LongInt;
  Left: LongInt;
  Width: LongInt;
  Panel: TRectangle;
  Grip: LongInt;
begin
  Strip := MakeRectangle(0, Scaled(2), RectangleWidth(PixelBounds), RectangleHeight(PixelBounds) - Scaled(2));
  if Theme.OutlinedLook then
    { Outlined: one separator line along the top. }
    DrawSeparatorHorizontal(Canvas, 0, RectangleWidth(PixelBounds), 0)
  else
    DrawSunkenEdge(Canvas, Strip);
  Grip := Scaled(14);
  if not FShowsSizeGrip then
    Grip := 0;
  if FShowsSimpleText then
  begin
    PaintPanelContent(Canvas, -1, MakeRectangle(Scaled(5), Strip.Top, RectangleWidth(Strip) - Scaled(8) - Grip,
      RectangleHeight(Strip)));
    if FShowsSizeGrip then
      DrawSizeGrip(Canvas, InflateRectangle(Strip, -BevelLine));
    Exit;
  end;
  Left := 0;
  for Index := 0 to High(FWidths) do
  begin
    Width := PanelWidth(Index, Left);
    Panel := MakeRectangle(Left, Strip.Top, Width, RectangleHeight(Strip));
    if Index = High(FWidths) then
      Panel.Right := Panel.Right - Grip;
    if Index > 0 then
      DrawEtchedVerticalLine(Canvas, Left, Strip.Top + Scaled(3), Strip.Bottom - Scaled(3));
    PaintPanelContent(Canvas, Index, MakeRectangle(Panel.Left + Scaled(5), Panel.Top,
      RectangleWidth(Panel) - Scaled(8), RectangleHeight(Panel)));
    Left := Left + Width;
  end;
  if FShowsSizeGrip then
    DrawSizeGrip(Canvas, InflateRectangle(Strip, -BevelLine));
end;

{ Pixels: panel Index's width, starting at Left (the last takes the
  rest). }
function TStatusBar.PanelWidth(Index, Left: LongInt): LongInt;
begin
  if Index = High(FWidths) then
    Result := RectangleWidth(PixelBounds) - Left
  else
    Result := Scaled(FWidths[Index]);
end;

end.
