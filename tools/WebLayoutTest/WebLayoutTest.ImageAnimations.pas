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
  Animated images on screen (Web.Paint.AnimatedImages): an <img> and a
  background image with two frames show the frame due as time passes,
  the display list comparison finds only the image's box changed, an
  animation below the viewport is paused where it stands until a paint
  draws it, and with reduced motion an animation shows its first frame.
}
unit WebLayoutTest.ImageAnimations;

{$mode objfpc}
{$H+}

interface

procedure CheckImageAnimations;

implementation

uses
  SysUtils, TestChecks, Drawing.Colors, Drawing.Surfaces, Drawing.Rectangles, Image.Model, Image.Frames, Web.Dom,
  Web.Layout.Document, Web.Layout.Damage, Web.Layout.Resources, Web.Paint.Painter, Web.Paint.ListSignatures,
  Web.Paint.AnimatedImages, WebLayoutTest.Pages;

const
  AnimationPage =
    '<!doctype html><body style="margin:0;background:#ffffff">' +
    '<img id=shown style="display:block;width:20px;height:20px;margin:10px">' +
    '<div id=tiles style="width:40px;height:20px;margin:10px;background:url(tile.gif)"></div>' +
    '<div style="height:1000px"></div>' +
    '<img id=below style="display:block;width:20px;height:20px"></body>';
  FrameDelay = 100;

var
  Red, Blue: TColor;

function TwoFrames: TAnimatedImage;
var
  Picture: TImage;
  Frame: TImageFrame;
  Index: Integer;
begin
  Result := TAnimatedImage.Create(20, 20);
  for Index := 0 to 1 do
  begin
    Picture := TImage.Create(20, 20);
    if Index = 0 then
      Picture.Fill(Red)
    else
      Picture.Fill(Blue);
    Frame := TImageFrame.Create(Picture);
    Frame.Delay := FrameDelay;
    Result.AddFrame(Frame);
  end;
  Result.Fill(Red);
end;

function PixelAt(const Surface: TSurface; X, Y: Integer): TColor;
begin
  Result := SurfaceLine(Surface, Y)[X];
end;

procedure CheckImageAnimations;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Surface: TSurface;
  Shown, Tile, Below: TImage;
  Start: QWord;
  NextDue: Int64;
  Before: TListSignature;
  Rectangles: TDamageRectangleArray;
  Index: Integer;
  Inside: Boolean;

  { One frame of the view: the animations advanced, the layout brought
    up to date, the viewport painted. }
  procedure Frame(Offset: Int64; ReducedMotion: Boolean = False);
  begin
    NextDue := -1;
    Layout.AdvanceImageAnimations(Start + Offset, ReducedMotion, NextDue);
    if Layout.NeedsUpdate then
      Layout.Update;
    Painter.Paint(Surface, MakeRectangle(0, 0, 300, 200));
    Layout.AcknowledgePaint;
  end;

begin
  Red := RgbColor(255, 0, 0);
  Blue := RgbColor(0, 0, 255);
  Layout := LayoutText(AnimationPage, 300, Document);
  Layout.SetViewport(300, 200, 1);
  Painter := TDocumentPainter.Create(Layout);
  CreateSurface(Surface, 300, 200, ColorBlack);
  try
    Shown := TwoFrames;
    Below := TwoFrames;
    Tile := TwoFrames;
    Layout.Resources.SetElementImage(Document.GetElementById('shown'), Shown, 20, 20);
    Layout.Resources.SetElementImage(Document.GetElementById('below'), Below, 20, 20);
    Layout.Resources.SetUrlImage('tile.gif', '', Tile);
    Check(IsPlayableAnimation(Shown), 'image animations: two whole frames play');
    Start := 1000000;
    Frame(0);
    Check(PixelAt(Surface, 15, 15) = Red, 'image animations: the first frame is shown');
    Check(PixelAt(Surface, 15, 45) = Red, 'image animations: a background image shows its first frame');
    { The paint drew the two in view: their clocks start. }
    Frame(10);
    Check((NextDue > 0) and (NextDue <= FrameDelay), 'image animations: the next frame is due (' +
      IntToStr(NextDue) + ' ms)');
    Painter.Refresh;
    Before := Painter.Signature;
    Frame(10 + FrameDelay + 5);
    Check(ShownAnimationFrame(Shown) = 1, 'image animations: the second frame is due after its delay');
    Check(PixelAt(Surface, 15, 15) = Blue, 'image animations: the second frame is painted');
    Check(PixelAt(Surface, 15, 45) = Blue, 'image animations: the background shows its second frame');
    Check(PixelAt(Surface, 100, 15) = RgbColor(255, 255, 255), 'image animations: the page around stays');
    { Only the images' boxes are found changed. }
    Check(SignatureDamage(Before, Painter.Signature, 0, 0, 300, 200, Rectangles) and (Length(Rectangles) > 0),
      'image animations: the lists tell what changed');
    Inside := True;
    for Index := 0 to High(Rectangles) do
      if (Rectangles[Index].Left < 9) or (Rectangles[Index].Top < 9) or (Rectangles[Index].Right > 51) or
        (Rectangles[Index].Bottom > 71) then
        Inside := False;
    Check(Inside, 'image animations: the damage is the images'' boxes only');
    { The image below the viewport was never drawn: it stands still. }
    Check(ShownAnimationFrame(Below) <= 0, 'image animations: an image out of sight does not play');
    { Scrolled away, the shown image's frame change is not drawn: it
      pauses there, and plays on when it is drawn again. }
    Layout.SetScrollOffset(nil, 0, 500);
    Frame(10 + 2 * FrameDelay + 5);
    Index := ShownAnimationFrame(Shown);
    Frame(10 + 5 * FrameDelay + 5);
    Frame(10 + 8 * FrameDelay + 5);
    Check(ShownAnimationFrame(Shown) = Index, 'image animations: an animation out of sight is paused');
    TakeAnimationResumed;
    Layout.SetScrollOffset(nil, 0, 0);
    Frame(10 + 9 * FrameDelay + 5);
    Check(TakeAnimationResumed, 'image animations: drawn again, it plays on');
    Frame(10 + 9 * FrameDelay + 10);
    Frame(10 + 10 * FrameDelay + 20);
    Check(ShownAnimationFrame(Shown) <> Index, 'image animations: ... and moves to its next frame');
    { Reduced motion: the first frame, and no next one. }
    Frame(10 + 11 * FrameDelay, True);
    Check((ShownAnimationFrame(Shown) = 0) and (NextDue < 0) and (PixelAt(Surface, 15, 15) = Red),
      'image animations: reduced motion shows the first frame');
  finally
    FreeSurface(Surface);
    Painter.Free;
    FreeLayout(Layout, Document);
  end;
end;

end.
