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
  The video area: black, with the picture the presenter made painted
  where it goes (MediaPlayer.Presenter, through the engine), or the
  player's icon while nothing is open (or a file has only sound). It
  tells the engine its size (the presenter converts frames to fit it),
  and passes on what the pointer does: a double click (full screen),
  the wheel (the volume), a move (full screen shows its controls) and
  the context menu.
}
unit MediaPlayer.VideoView;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Messages,
  Drawing.Canvas,
  Controls.Base,
  MediaPlayer.Engine,
  MediaPlayer.VideoGeometry;

type
  TViewWheelEvent = procedure(Sender: TControl; Steps: LongInt) of object;

  TVideoView = class(TControl)
  private
    FEngine: TPlaybackEngine;
    FFrameMode: TFrameMode;
    FAspect: TAspectOverride;
    FOnDoubleClicked: TControlEvent;
    FOnWheelTurned: TViewWheelEvent;
    FOnPointerMoved: TControlEvent;
    FOnClicked: TControlEvent;
    FPictures: Int64;
    FSubtitle: string;
    procedure SetFrameMode(Value: TFrameMode);
    procedure SetAspect(Value: TAspectOverride);
    procedure SetSubtitle(const Value: string);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Layout; override;
    procedure DoubleClick(X, Y: LongInt; Button: LongWord); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure Wheel(Steps: LongInt); override;
  public
    constructor Create(AParent: TControl); override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { Tells the engine the area and the modes again (a file opened). }
    procedure UpdateGeometry;
    property Engine: TPlaybackEngine read FEngine write FEngine;
    property FrameMode: TFrameMode read FFrameMode write SetFrameMode;
    property Aspect: TAspectOverride read FAspect write SetAspect;
    { Pictures painted (the test counts them). }
    property Pictures: Int64 read FPictures;
    { Text shown over the bottom of the picture (subtitles, messages). }
    property Subtitle: string read FSubtitle write SetSubtitle;
    property OnDoubleClicked: TControlEvent read FOnDoubleClicked write FOnDoubleClicked;
    property OnWheelTurned: TViewWheelEvent read FOnWheelTurned write FOnWheelTurned;
    property OnPointerMoved: TControlEvent read FOnPointerMoved write FOnPointerMoved;
    property OnClicked: TControlEvent read FOnClicked write FOnClicked;
  end;

implementation

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Windowing.Connection,
  Controls.Text,
  Controls.IconTheme,
  MediaPlayer.Presenter;

const
  Black = TColor($FF000000);
  SubtitleColor = TColor($FFFFFFFF);
  SubtitleShadow = TColor($FF000000);

constructor TVideoView.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FFrameMode := FrameFit;
end;

procedure TVideoView.SetFrameMode(Value: TFrameMode);
begin
  FFrameMode := Value;
  UpdateGeometry;
end;

procedure TVideoView.SetAspect(Value: TAspectOverride);
begin
  FAspect := Value;
  UpdateGeometry;
end;

procedure TVideoView.SetSubtitle(const Value: string);
begin
  if Value = FSubtitle then
    Exit;
  FSubtitle := Value;
  Invalidate;
end;

procedure TVideoView.UpdateGeometry;
begin
  if FEngine <> nil then
    FEngine.SetGeometry(RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), FFrameMode, FAspect);
  Invalidate;
end;

procedure TVideoView.Layout;
begin
  inherited Layout;
  UpdateGeometry;
end;

procedure TVideoView.ReceiveMessage(var Message: TPostedMessage);
begin
  if Message.Code = MessagePictureReady then
    Invalidate
  else
    inherited ReceiveMessage(Message);
end;

procedure TVideoView.Paint(var Canvas: TCanvas);
var
  Width, Height, Size, TextWidthPixels, Baseline: LongInt;
  Picture: TSurface;
  Box: TPictureBox;
  Area: TRectangle;
  Painted: Boolean;
begin
  Width := RectangleWidth(PixelBounds);
  Height := RectangleHeight(PixelBounds);
  Painted := False;
  if (FEngine <> nil) and FEngine.HasVideo then
  begin
    if FEngine.LockPicture(Picture, Box) then
      try
        DrawSurface(Canvas, Picture, SurfaceBounds(Picture), Box.Left, Box.Top, False, 255);
        { The bars around the picture. }
        FillRectangle(Canvas, MakeRectangle(0, 0, Width, Box.Top), Black);
        FillRectangle(Canvas, MakeRectangle(0, Box.Top + Box.Height, Width, Height - Box.Top - Box.Height), Black);
        FillRectangle(Canvas, MakeRectangle(0, Box.Top, Box.Left, Box.Height), Black);
        FillRectangle(Canvas, MakeRectangle(Box.Left + Box.Width, Box.Top, Width - Box.Left - Box.Width, Box.Height),
          Black);
        Painted := True;
        Inc(FPictures);
      finally
        FEngine.UnlockPicture;
      end;
  end;
  if not Painted then
  begin
    FillRectangle(Canvas, MakeRectangle(0, 0, Width, Height), Black);
    if (FEngine = nil) or not FEngine.HasVideo then
    begin
      Size := 96;
      if Unscaled(Height) < 160 then
        Size := 48;
      Area := MakeRectangle(Width div 2 - Scaled(Size) div 2, Height div 2 - Scaled(Size) div 2, Scaled(Size),
        Scaled(Size));
      DrawThemeIcon(Canvas, 'app-media-player', Area);
    end;
  end;
  if FSubtitle <> '' then
  begin
    TextWidthPixels := TextWidth(ControlBoldFace, FSubtitle);
    Baseline := Height - Scaled(28);
    Area := MakeRectangle((Width - TextWidthPixels) div 2, Baseline, TextWidthPixels + Scaled(2), Scaled(22));
    DrawTextInBox(Canvas, ControlBoldFace, FSubtitle, OffsetRectangle(Area, Scaled(1), Scaled(1)), AlignTextLeft,
      SubtitleShadow);
    DrawTextInBox(Canvas, ControlBoldFace, FSubtitle, Area, AlignTextLeft, SubtitleColor);
  end;
end;

procedure TVideoView.DoubleClick(X, Y: LongInt; Button: LongWord);
begin
  if (Button = 1) and Assigned(FOnDoubleClicked) then
    FOnDoubleClicked(Self);
end;

procedure TVideoView.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  SetFocus;
  if (Button = 1) and Assigned(FOnClicked) then
    FOnClicked(Self);
end;

procedure TVideoView.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if Assigned(FOnPointerMoved) then
    FOnPointerMoved(Self);
end;

procedure TVideoView.Wheel(Steps: LongInt);
begin
  if Assigned(FOnWheelTurned) then
    FOnWheelTurned(Self, Steps);
end;

end.
