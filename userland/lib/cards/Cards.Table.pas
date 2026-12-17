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
  A card table: a control painted as green baize (lighter towards the
  top, as if lit from above) on which a game draws its cards. It holds
  the cards' pictures (Cards.Images) at the size the game picks, the
  back in use, and a timer for animations that runs only while a game
  asks for frames. Games derive from it and paint in PaintTable.
}
unit Cards.Table;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Timers,
  Cards.Backs,
  Cards.Images;

const
  { Milliseconds between frames of an animation. }
  FrameInterval = 16;

type
  TCardTable = class(TControl)
  private
    FImages: TCardImages;
    FBack: TCardBack;
    FFrameTimer: TTimer;
    procedure SetBack(Value: TCardBack);
    procedure FrameTick(Sender: TTimer);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    { The cards and everything on the baize; the size is PixelBounds'. }
    procedure PaintTable(var Canvas: TCanvas); virtual;
    { A frame of an animation is due (while AnimationRunning). }
    procedure AnimationFrame(Now: QWord); virtual;
    procedure StartAnimation;
    procedure StopAnimation;
    function AnimationRunning: Boolean;
    { The control's size in pixels. }
    function TableWidth: LongInt;
    function TableHeight: LongInt;
    { Text in white with a dark shadow, centred in Box, Points tenths of
      a point high (bold or not). }
    procedure DrawTableText(const Canvas: TCanvas; const Caption: string; const Box: TRectangle; PointTenths: LongWord;
      Bold: Boolean);
    { As DrawTableText on a dark rounded label. }
    procedure DrawTableBadge(const Canvas: TCanvas; const Caption: string; CentreX, CentreY: LongInt;
      PointTenths: LongWord; Fill: TColor);
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    property Images: TCardImages read FImages;
    property Back: TCardBack read FBack write SetBack;
  end;

const
  FeltTop: TColor = $FF2F8153;
  FeltBottom: TColor = $FF1A5634;
  TableTextColor: TColor = $FFFFFFFF;
  TableTextShadow: TColor = $A0000000;

implementation

uses
  Font.Faces,
  Windowing.Fonts,
  Windowing.Connection,
  Drawing.SmoothRoundedRectangles,
  Controls.Text;

constructor TCardTable.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FImages := TCardImages.Create;
  FImages.SetCardWidth(72);
  FFrameTimer := TTimer.Create(Self);
  FFrameTimer.Interval := FrameInterval;
  FFrameTimer.OnTimer := @FrameTick;
  FFrameTimer.Enabled := False;
  CanFocus := True;
  StopsAtTab := True;
end;

destructor TCardTable.Destroy;
begin
  FFrameTimer.Free;
  FImages.Free;
  inherited Destroy;
end;

procedure TCardTable.SetBack(Value: TCardBack);
begin
  if FBack = Value then
    Exit;
  FBack := Value;
  Invalidate;
end;

function TCardTable.TableWidth: LongInt;
begin
  Result := RectangleWidth(PixelBounds);
end;

function TCardTable.TableHeight: LongInt;
begin
  Result := RectangleHeight(PixelBounds);
end;

procedure TCardTable.Paint(var Canvas: TCanvas);
begin
  FillVerticalGradient(Canvas, MakeRectangle(0, 0, TableWidth, TableHeight), FeltTop, FeltBottom);
  PaintTable(Canvas);
end;

procedure TCardTable.PaintTable(var Canvas: TCanvas);
begin
end;

procedure TCardTable.AnimationFrame(Now: QWord);
begin
end;

procedure TCardTable.FrameTick(Sender: TTimer);
begin
  AnimationFrame(TimerClock);
end;

procedure TCardTable.StartAnimation;
begin
  if not FFrameTimer.Enabled then
    FFrameTimer.Start;
end;

procedure TCardTable.StopAnimation;
begin
  FFrameTimer.Stop;
end;

function TCardTable.AnimationRunning: Boolean;
begin
  Result := FFrameTimer.Enabled;
end;

function TableFace(PointTenths: LongWord; Bold: Boolean): PFontFace;
begin
  Result := FontFace(PointTenths, Bold);
  if Result = nil then
    Result := ControlFace;
end;

procedure TCardTable.DrawTableText(const Canvas: TCanvas; const Caption: string; const Box: TRectangle;
  PointTenths: LongWord; Bold: Boolean);
var
  Face: PFontFace;
begin
  Face := TableFace(PointTenths, Bold);
  DrawTextInBox(Canvas, Face, Caption, OffsetRectangle(Box, 1, 1), AlignTextCenter, TableTextShadow);
  DrawTextInBox(Canvas, Face, Caption, Box, AlignTextCenter, TableTextColor);
end;

procedure TCardTable.DrawTableBadge(const Canvas: TCanvas; const Caption: string; CentreX, CentreY: LongInt;
  PointTenths: LongWord; Fill: TColor);
var
  Face: PFontFace;
  Width, Height: LongInt;
  Box: TRectangle;
begin
  Face := TableFace(PointTenths, True);
  Width := TextWidth(Face, Caption) + 2 * TextHeight(Face) div 2 + Scaled(8);
  Height := TextHeight(Face) + Scaled(6);
  Box := MakeRectangle(CentreX - Width div 2, CentreY - Height div 2, Width, Height);
  FillSmoothRoundedRectangle(Canvas, Box, Height / 2, Fill);
  DrawTextInBox(Canvas, Face, Caption, Box, AlignTextCenter, TableTextColor);
end;

end.
