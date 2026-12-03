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
  A window's caret: the bar a control that draws its own text (a code
  editor, a grid's cell) asks the window for (TControl.CreateCaret,
  SetCaretPosition, ShowCaret), as its toolkit expects of the system.

  One per window, the focused control's: the window draws it over
  everything its controls painted, inverting the pixels under it (so
  it shows on any background and the control need not know of it),
  and blinks it (Windowing.InputMetrics' CaretBlinkTime) on a timer of
  its own. It shows only while the window is active, and starts shown
  whenever it moves, so a caret that is typed with stays visible. The
  controls' own carets (the edit boxes') are theirs and do not use it.
}
unit Controls.Caret;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Surfaces,
  Drawing.Canvas,
  Windowing.Messages,
  Controls.Timers,
  Controls.Base;

type
  TWindowCaret = class
  private
    FOwner: TControl;
    FArea: TRectangle;
    FShown: Boolean;
    FWindowActive: Boolean;
    FBlinkStart: QWord;
    FTimer: TTimer;
    FReceiver: TMessageReceiver;
    { While the window paints: the caret as it was when the paint began
      (what is changed meanwhile is painted at the end of it). }
    FPainting: Boolean;
    FPaintStartArea: TRectangle;
    FPaintStartVisible: Boolean;
    procedure Blinked(Sender: TTimer);
    procedure InvalidateArea;
    function Visible: Boolean;
  public
    { Receiver: the window, which the timer's ticks are delivered to. }
    constructor Create(Receiver: TMessageReceiver);
    destructor Destroy; override;
    { What TControlHost.SetCaret says: Control's caret at Area (window
      pixels), shown or not; Control nil takes it away. }
    procedure SetCaret(Control: TControl; const Area: TRectangle; Shown: Boolean);
    procedure ControlRemoved(Control: TControl);
    procedure SetWindowActive(Active: Boolean);
    { Around the painting of the window's controls: a caret hidden and
      shown again meanwhile (a toolkit hiding it while it draws) asks
      for no painting; one that ends up elsewhere or otherwise has its
      old and new places painted again. }
    procedure BeginPaint;
    procedure EndPaint;
    { Draws the caret over the painted window (Canvas: the window's,
      origin at its top left), where the canvas's clip lets it. }
    procedure Paint(const Canvas: TCanvas);
    property Owner: TControl read FOwner;
  end;

implementation

uses
  Windowing.InputMetrics;

constructor TWindowCaret.Create(Receiver: TMessageReceiver);
begin
  inherited Create;
  FReceiver := Receiver;
  FWindowActive := True;
end;

destructor TWindowCaret.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

function TWindowCaret.Visible: Boolean;
begin
  Result := (FOwner <> nil) and FShown and FWindowActive and not RectangleIsEmpty(FArea);
end;

procedure TWindowCaret.InvalidateArea;
begin
  if FPainting then
    Exit;
  if (FOwner <> nil) and not RectangleIsEmpty(FArea) and (FOwner.Host <> nil) then
    FOwner.Host.InvalidatePixels(FArea);
end;

procedure TWindowCaret.Blinked(Sender: TTimer);
begin
  InvalidateArea;
end;

procedure TWindowCaret.SetCaret(Control: TControl; const Area: TRectangle; Shown: Boolean);
begin
  { Another control's caret going: this one is not it. }
  if (Control = nil) or not Shown then
    if (FOwner <> nil) and (Control <> nil) and (Control <> FOwner) then
      Exit;
  { Nothing changes: nothing to paint again, and the blink goes on (a
    toolkit puts its caret where it already is after every paint). }
  if (Control = FOwner) and RectanglesAreEqual(Area, FArea) and ((Shown and (Control <> nil)) = FShown) then
    Exit;
  InvalidateArea;
  FOwner := Control;
  FArea := Area;
  FShown := Shown and (Control <> nil);
  FBlinkStart := TimerClock;
  InvalidateArea;
  if Visible and (FTimer = nil) then
  begin
    FTimer := TTimer.Create(FReceiver);
    FTimer.Interval := CaretBlinkTime;
    FTimer.OnTimer := @Blinked;
  end
  else if not Visible and (FTimer <> nil) then
  begin
    FTimer.Free;
    FTimer := nil;
  end
  else if FTimer <> nil then
    { The blink starts again with the caret shown. }
    FTimer.Start;
end;

procedure TWindowCaret.ControlRemoved(Control: TControl);
begin
  if Control = FOwner then
    SetCaret(nil, FArea, False);
end;

procedure TWindowCaret.SetWindowActive(Active: Boolean);
begin
  if FWindowActive = Active then
    Exit;
  FWindowActive := Active;
  FBlinkStart := TimerClock;
  InvalidateArea;
end;

procedure TWindowCaret.BeginPaint;
begin
  FPainting := True;
  FPaintStartArea := FArea;
  FPaintStartVisible := Visible;
end;

procedure TWindowCaret.EndPaint;
begin
  FPainting := False;
  if (Visible = FPaintStartVisible) and (not Visible or RectanglesAreEqual(FArea, FPaintStartArea)) then
    Exit;
  if FPaintStartVisible and (FOwner <> nil) and (FOwner.Host <> nil) and not RectangleIsEmpty(FPaintStartArea) then
    FOwner.Host.InvalidatePixels(FPaintStartArea);
  InvalidateArea;
end;

{ Every pixel of Area (surface coordinates) its colour's opposite. }
procedure InvertPixels(const Canvas: TCanvas; const Area: TRectangle);
var
  Index: LongInt;
  Piece: TRectangle;
  X: LongInt;
  Y: LongInt;
  Pixel: PLongWord;
begin
  for Index := 0 to Canvas.Clip.Count - 1 do
  begin
    if not IntersectRectangles(Canvas.Clip.Rectangles[Index], Area, Piece) then
      Continue;
    if not IntersectRectangles(Piece, SurfaceBounds(Canvas.Surface), Piece) then
      Continue;
    for Y := Piece.Top to Piece.Bottom - 1 do
    begin
      Pixel := Canvas.Surface.Pixels + PtrInt(Y) * Canvas.Surface.Stride + Piece.Left;
      for X := Piece.Left to Piece.Right - 1 do
      begin
        Pixel^ := Pixel^ xor $00FFFFFF;
        Inc(Pixel);
      end;
    end;
  end;
end;

procedure TWindowCaret.Paint(const Canvas: TCanvas);
begin
  if not Visible or not CaretShownAt(FBlinkStart, TimerClock) then
    Exit;
  InvertPixels(Canvas, OffsetRectangle(FArea, Canvas.OriginX, Canvas.OriginY));
end;

end.
