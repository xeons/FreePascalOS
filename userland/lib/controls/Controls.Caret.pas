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
  A window's caret: the bar where typing goes, one per window, the
  focused control's. A control that draws its own text either asks the
  window for a caret the window draws (TControl.CreateCaret,
  SetCaretPosition, ShowCaret: what a toolkit such as the LCL expects
  of the system), drawn over everything the controls painted by
  inverting the pixels under it (so it shows on any background and the
  control need not know of it), or draws the bar itself and only tells
  the window where it is (TControl.PlaceOwnCaret, as the edit boxes
  do), asking as it paints whether the bar shows now
  (TControl.OwnCaretShowsNow).

  Either way the window blinks it: shown, then hidden, every
  CaretBlinkInterval milliseconds (Windowing.CaretSettings), with only
  the caret's rectangle painted again each time. It starts shown again
  whenever it moves and on every key (RestartBlink), so a caret that is
  typed with stays visible. It shows only while the window is active
  and its control has the focus; otherwise it is hidden and its timer
  stopped, so a window that is not being typed in never wakes for it.

  A toolkit may hide its caret while it paints and show it again where
  it was (between BeginPaint and EndPaint): that neither paints it
  again nor starts its blink over.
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
    { Where the blink is: in its shown half or its hidden one. }
    FPhaseShown: Boolean;
    FTimer: TTimer;
    FReceiver: TMessageReceiver;
    { While the window paints: the caret as it was when the paint began
      (what is changed meanwhile is painted at the end of it), and
      whether its blink starts over then. }
    FPainting: Boolean;
    FPaintStartArea: TRectangle;
    FPaintStartVisible: Boolean;
    FPaintStartPhase: Boolean;
    FRestartAfterPaint: Boolean;
    procedure Blinked(Sender: TTimer);
    procedure InvalidateRectangle(const Area: TRectangle);
    procedure InvalidateArea;
    { The blink starts over, shown (its timer counting from now). }
    procedure StartBlinkOver;
    { The timer runs while the caret is visible and blinks, and only
      then. }
    procedure UpdateTimer;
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
    { A key was pressed: the caret shows at once, its blink starting
      over. }
    procedure RestartBlink;
    { Whether Control's caret is to be drawn now: it is the caret's
      owner, the caret is visible and in the shown half of its blink. }
    function ShowsNow(Control: TControl): Boolean;
    { Whether its blink's timer runs. }
    function Blinking: Boolean;
    { Around the painting of the window's controls: a caret hidden and
      shown again meanwhile (a toolkit hiding it while it draws) asks
      for no painting; one that ends up elsewhere or otherwise has its
      old and new places painted again. }
    procedure BeginPaint;
    procedure EndPaint;
    { Draws the caret over the painted window (Canvas: the window's,
      origin at its top left), where the canvas's clip lets it, unless
      its control draws it. }
    procedure Paint(const Canvas: TCanvas);
    property Owner: TControl read FOwner;
  end;

implementation

uses
  Windowing.CaretSettings;

constructor TWindowCaret.Create(Receiver: TMessageReceiver);
begin
  inherited Create;
  FReceiver := Receiver;
  FWindowActive := True;
  FPhaseShown := True;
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

function TWindowCaret.Blinking: Boolean;
begin
  Result := (FTimer <> nil) and FTimer.Enabled;
end;

procedure TWindowCaret.InvalidateRectangle(const Area: TRectangle);
begin
  if (FOwner <> nil) and not RectangleIsEmpty(Area) and (FOwner.Host <> nil) then
    FOwner.Host.InvalidatePixels(Area);
end;

procedure TWindowCaret.InvalidateArea;
begin
  if not FPainting then
    InvalidateRectangle(FArea);
end;

procedure TWindowCaret.UpdateTimer;
begin
  if FPainting then
    Exit;
  if Visible and (CaretBlinkInterval > 0) then
  begin
    if FTimer = nil then
    begin
      { (Running from now.) }
      FTimer := TTimer.Create(FReceiver);
      FTimer.OnTimer := @Blinked;
      FTimer.Interval := CaretBlinkInterval;
    end;
  end
  else if FTimer <> nil then
  begin
    FTimer.Free;
    FTimer := nil;
  end;
end;

procedure TWindowCaret.StartBlinkOver;
begin
  FPhaseShown := True;
  if FPainting then
    FRestartAfterPaint := True
  else if FTimer <> nil then
    FTimer.Start;
end;

procedure TWindowCaret.Blinked(Sender: TTimer);
begin
  if not Visible then
  begin
    UpdateTimer;
    Exit;
  end;
  FPhaseShown := not FPhaseShown;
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
  if FPainting and (Visible = FPaintStartVisible) and RectanglesAreEqual(FArea, FPaintStartArea) then
  begin
    { Back as it was when the paint began (hidden while a toolkit drew,
      shown again): its blink goes on where it was. }
    FPhaseShown := FPaintStartPhase;
    FRestartAfterPaint := False;
  end
  else
    StartBlinkOver;
  InvalidateArea;
  UpdateTimer;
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
  InvalidateArea;
  FWindowActive := Active;
  StartBlinkOver;
  InvalidateArea;
  UpdateTimer;
end;

procedure TWindowCaret.RestartBlink;
begin
  if not Visible then
    Exit;
  if not FPhaseShown then
    InvalidateArea;
  StartBlinkOver;
end;

function TWindowCaret.ShowsNow(Control: TControl): Boolean;
begin
  Result := (Control = FOwner) and Visible and FPhaseShown;
end;

procedure TWindowCaret.BeginPaint;
begin
  FPainting := True;
  FPaintStartArea := FArea;
  FPaintStartVisible := Visible;
  FPaintStartPhase := FPhaseShown;
  FRestartAfterPaint := False;
end;

procedure TWindowCaret.EndPaint;
begin
  FPainting := False;
  UpdateTimer;
  if FRestartAfterPaint then
  begin
    FRestartAfterPaint := False;
    if FTimer <> nil then
      FTimer.Start;
  end;
  if (Visible = FPaintStartVisible) and (not Visible or RectanglesAreEqual(FArea, FPaintStartArea)) then
    Exit;
  { Its old place and its new one painted again: a caret its control
    draws was drawn in this paint only as far as the paint reached. }
  if FPaintStartVisible then
    InvalidateRectangle(FPaintStartArea);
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
  if not Visible or not FPhaseShown or FOwner.CaretPaintedByControl then
    Exit;
  InvertPixels(Canvas, OffsetRectangle(FArea, Canvas.OriginX, Canvas.OriginY));
end;

end.
