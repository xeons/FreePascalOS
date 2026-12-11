{
  Animated images (GIF, APNG, animated WebP) as the loader hands them to
  the resource sink: decoded on the image thread into frames that are
  each the whole picture (composited, scaled down with the rest when
  the image is), so a painter only picks one by time and draws it. The
  sink gets a TAnimatedImage whose own pixels are the first frame (what
  a painter that knows nothing of animation shows) and Info.Animated.

  The timing follows browsers: a frame delay of 10 ms or less counts as
  100 ms, and LoopCount 0 repeats for ever. An animation whose frames
  would take more than AnimationMemoryLimit bytes keeps its first frame
  only.
}
unit Web.Loading.ImageAnimations;

{$mode objfpc}
{$H+}

interface

uses
  Image.Model,
  Image.Frames;

const
  AnimationMemoryLimit = 96 * 1024 * 1024;

{ Animation as frames of whole pictures, at most MaximumWidth x
  MaximumHeight (0: as they are); nil when it cannot be (one frame, too
  large): the caller then shows Animation's own pixels. Downscaled says
  whether the frames were made smaller. }
function FlattenAnimation(Animation: TAnimatedImage; MaximumWidth, MaximumHeight: Integer;
  out Downscaled: Boolean): TAnimatedImage;
{ The delay a frame is shown for (browsers' rule for short delays). }
function EffectiveFrameDelay(Delay: LongInt): LongInt;
{ For painters: the frame to show ElapsedMilliseconds after the
  animation started, and how long until the next change (-1 when the
  animation has stopped on its last frame). }
function AnimationFrameAt(Animation: TAnimatedImage; ElapsedMilliseconds: Int64;
  out MillisecondsToNextFrame: Int64): Integer;

implementation

uses
  SysUtils,
  Image.Compositing,
  Image.Scaling;

function EffectiveFrameDelay(Delay: LongInt): LongInt;
begin
  if Delay <= 10 then
    Result := 100
  else
    Result := Delay;
end;

function FlattenAnimation(Animation: TAnimatedImage; MaximumWidth, MaximumHeight: Integer;
  out Downscaled: Boolean): TAnimatedImage;
var
  Compositor: TFrameCompositor;
  Index: Integer;
  Width, Height: LongInt;
  Picture, Scaled: TImage;
  Frame: TImageFrame;
begin
  Result := nil;
  Downscaled := False;
  if (Animation.FrameCount < 2) or (Animation.Width <= 0) or (Animation.Height <= 0) then
    Exit;
  Width := Animation.Width;
  Height := Animation.Height;
  if (MaximumWidth > 0) and (MaximumHeight > 0) and ((Width > MaximumWidth) or (Height > MaximumHeight)) then
  begin
    FitSize(Width, Height, MaximumWidth, MaximumHeight, Width, Height);
    Downscaled := True;
  end;
  if Int64(Width) * Height * 4 * Animation.FrameCount > AnimationMemoryLimit then
    Exit;
  Compositor := TFrameCompositor.Create(Animation);
  try
    Result := TAnimatedImage.Create(Width, Height);
    try
      Result.LoopCount := Animation.LoopCount;
      Result.BackgroundColor := Animation.BackgroundColor;
      for Index := 0 to Animation.FrameCount - 1 do
      begin
        Picture := Compositor.RenderFrame(Index);
        if Downscaled then
          Scaled := ThumbnailImage(Picture, Width, Height)
        else
          Scaled := Picture.Clone;
        Frame := TImageFrame.Create(Scaled);
        Frame.Delay := EffectiveFrameDelay(Animation.Frames[Index].Delay);
        Frame.Blend := FrameBlendSource;
        Frame.Disposal := FrameDisposalNone;
        Result.AddFrame(Frame);
      end;
      Move(Result.Frames[0].Image.Pixels^, Result.Pixels^, PtrUInt(Width) * PtrUInt(Height) * SizeOf(LongWord));
    except
      FreeAndNil(Result);
      raise;
    end;
  finally
    Compositor.Free;
  end;
end;

function AnimationFrameAt(Animation: TAnimatedImage; ElapsedMilliseconds: Int64;
  out MillisecondsToNextFrame: Int64): Integer;
var
  Total, Position, Start: Int64;
  Index: Integer;
begin
  MillisecondsToNextFrame := -1;
  Result := 0;
  if Animation.FrameCount < 2 then
    Exit;
  Total := 0;
  for Index := 0 to Animation.FrameCount - 1 do
    Inc(Total, EffectiveFrameDelay(Animation.Frames[Index].Delay));
  if ElapsedMilliseconds < 0 then
    ElapsedMilliseconds := 0;
  if (Animation.LoopCount > 0) and (ElapsedMilliseconds >= Total * Animation.LoopCount) then
    Exit(Animation.FrameCount - 1);
  Position := ElapsedMilliseconds mod Total;
  Start := 0;
  for Index := 0 to Animation.FrameCount - 1 do
  begin
    if Position < Start + EffectiveFrameDelay(Animation.Frames[Index].Delay) then
    begin
      MillisecondsToNextFrame := Start + EffectiveFrameDelay(Animation.Frames[Index].Delay) - Position;
      Exit(Index);
    end;
    Inc(Start, EffectiveFrameDelay(Animation.Frames[Index].Delay));
  end;
end;

end.
