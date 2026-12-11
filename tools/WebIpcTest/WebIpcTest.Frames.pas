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
  WebIpcTest: the browser's side of a renderer's frames
  (WebView.RemoteFrames) against a fake renderer. The renderer replaces
  its surface (a new size, or the same size again), presents frames of
  the current and of replaced surfaces, frames larger than their surface,
  damage and viewports of any size and document sizes that are not
  numbers, while the browser side scrolls the last frame (async
  scrolling) and paints it at changing sizes. A replaced surface is
  poisoned when the frames let it go (its memory kept), so a frame read
  from it after that shows up in the view's picture.
}
unit WebIpcTest.Frames;

{$mode objfpc}
{$H+}

interface

procedure RunFrameChecks;

implementation

uses
  SysUtils,
  Math,
  TestChecks,
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Drawing.Canvas,
  WebIpc.ViewMessages,
  WebView.RemoteFrames;

const
  Poison = TColor($FFFF00FF);
  TestRed = TColor($FFCC0000);
  TestBlue = TColor($FF0000CC);

type
  { A renderer's shared section: when the frames free it, its pixels are
    poisoned, not freed (the test frees them at the end). }
  TFakeSection = class
  public
    Surface: TSurface;
    Released: Boolean;
    destructor Destroy; override;
  end;

var
  Sections: array of TSurface;

destructor TFakeSection.Destroy;
var
  Canvas: TCanvas;
begin
  BeginCanvas(Canvas, Surface);
  FillRectangle(Canvas, MakeRectangle(0, 0, Surface.Width, Surface.Height), Poison);
  inherited Destroy;
end;

function NewSection(Width, Height: LongInt; Color: TColor; out Section: TFakeSection): Boolean;
var
  Canvas: TCanvas;
begin
  Section := TFakeSection.Create;
  Result := CreateSurface(Section.Surface, Width, Height, Color);
  if not Result then
  begin
    Section.Released := True;
    FreeAndNil(Section);
    Exit;
  end;
  SetLength(Sections, Length(Sections) + 1);
  Sections[High(Sections)] := Section.Surface;
  BeginCanvas(Canvas, Section.Surface);
  FillRectangle(Canvas, MakeRectangle(0, 0, Width, Height), Color);
end;

function FrameOf(SurfaceId: LongWord; Width, Height: LongInt): TIpcFrameInfo;
begin
  Result := Default(TIpcFrameInfo);
  Result.SurfaceId := SurfaceId;
  Result.Width := Width;
  Result.Height := Height;
  Result.DamageRight := Width;
  Result.DamageBottom := Height;
  Result.ViewportWidth := Width - 10;
  Result.ViewportHeight := Height;
  Result.DocumentWidth := Width - 10;
  Result.DocumentHeight := Height * 10;
end;

function SurfaceHas(const Surface: TSurface; Color: TColor): Boolean;
var
  X, Y: LongInt;
begin
  Result := False;
  for Y := 0 to Surface.Height - 1 do
    for X := 0 to Surface.Width - 1 do
      if SurfaceLine(Surface, Y)[X] = Color then
        Exit(True);
end;

procedure CheckReplacedSurfaces;
var
  Frames: TRemoteFrames;
  First, Second: TFakeSection;
  Info: TIpcFrameInfo;
  Damage: TRectangle;
  View: TSurface;
  Canvas: TCanvas;
begin
  Frames := TRemoteFrames.Create;
  try
    Check(NewSection(200, 100, TestRed, First), 'frames: a section');
    Frames.TakeSurface(1, First, First.Surface);
    Info := FrameOf(1, 200, 100);
    Check(Frames.TakeFrame(Info, Damage), 'frames: a frame of the surface is taken');
    Check((RectangleWidth(Damage) = 200) and (RectangleHeight(Damage) = 100), 'frames: a new picture is damaged whole');
    Check(not Frames.TakeFrame(FrameOf(2, 200, 100), Damage), 'frames: a frame of another surface is refused');
    Check(not Frames.TakeFrame(FrameOf(1, 201, 100), Damage), 'frames: a frame wider than its surface is refused');
    Check(not Frames.TakeFrame(FrameOf(1, 200, 0), Damage), 'frames: an empty frame is refused');
    { The renderer resizes: the old section goes, its frames are refused. }
    Check(NewSection(300, 150, TestBlue, Second), 'frames: a second section');
    Frames.TakeSurface(2, Second, Second.Surface);
    Check(not Frames.TakeFrame(Info, Damage), 'frames: a frame of the replaced surface is refused');
    Check(Frames.TakeFrame(FrameOf(2, 300, 150), Damage), 'frames: the new surface''s frame is taken');
    Check(CreateSurface(View, 320, 160, ColorBlack), 'frames: a view');
    BeginCanvas(Canvas, View);
    Frames.Paint(Canvas, 320, 160);
    Check(not SurfaceHas(View, Poison), 'frames: nothing of the replaced section is shown');
    Check((SurfaceLine(View, 10)[10] = TestBlue) and (SurfaceLine(View, 155)[10] = ColorWhite) and
      (SurfaceLine(View, 10)[310] = ColorWhite), 'frames: the frame, white around it');
    { The renderer ends: no surface; the last frame stays shown. }
    Frames.TakeSurface(0, nil, Default(TSurface));
    Check(not Frames.TakeFrame(FrameOf(2, 300, 150), Damage), 'frames: no surface, no frame');
    Check(Frames.HasFrame, 'frames: the last frame stays');
    FreeSurface(View);
  finally
    Frames.Free;
  end;
end;

procedure CheckAsyncScrolling;
var
  Frames: TRemoteFrames;
  Section: TFakeSection;
  Info: TIpcFrameInfo;
  Damage: TRectangle;
  View: TSurface;
  Canvas: TCanvas;
  Paint: TCanvas;
  Y: LongInt;
begin
  Frames := TRemoteFrames.Create;
  try
    Check(NewSection(100, 100, ColorWhite, Section), 'scrolling: a section');
    { Rows of the renderer's picture told apart by their colour. }
    BeginCanvas(Paint, Section.Surface);
    for Y := 0 to 99 do
      FillRectangle(Paint, MakeRectangle(0, Y, 100, 1), TColor($FF000000 or LongWord(Y)));
    Frames.TakeSurface(1, Section, Section.Surface);
    Info := FrameOf(1, 100, 100);
    Info.ViewportWidth := 90;
    Info.ScrollY := 50;
    Info.DocumentHeight := 400;
    Info.InputHandled := 3;
    Check(Frames.TakeFrame(Info, Damage), 'scrolling: a frame');
    Check(Frames.Shift(-80, 4), 'scrolling: the last frame moves');
    Check(Frames.ScrollShift = -50, 'scrolling: the shift stops at the top (' + FloatToStr(Frames.ScrollShift) + ')');
    Frames.Shift(1000, 5);
    Check(Frames.ScrollShift = 250, 'scrolling: the shift stops at the end of the document');
    Frames.Shift(-230, 6);
    Check(Frames.ScrollShift = 20, 'scrolling: down by 20');
    Check(CreateSurface(View, 100, 100, ColorBlack), 'scrolling: a view');
    BeginCanvas(Canvas, View);
    Frames.Paint(Canvas, 100, 100);
    Check(SurfaceLine(View, 0)[5] = TColor($FF000000 or 20), 'scrolling: the frame moved up by the shift');
    Check(SurfaceLine(View, 85)[5] = ColorWhite, 'scrolling: white where nothing is known yet');
    Check(SurfaceLine(View, 0)[95] = TColor($FF000000), 'scrolling: the scroll bar stays');
    { A frame that had not handled the input that scrolled keeps the shift. }
    Info.InputHandled := 5;
    Frames.TakeFrame(Info, Damage);
    Check(Frames.ScrollShift = 20, 'scrolling: an older frame keeps the shift');
    Info.InputHandled := 6;
    Frames.TakeFrame(Info, Damage);
    Check(Frames.ScrollShift = 0, 'scrolling: the frame that handled the input takes over');
    Check(RectangleHeight(Damage) = 100, 'scrolling: and is shown whole');
    { Lies about the document and the viewport. }
    Info.DocumentHeight := Infinity;
    Info.ScrollY := NaN;
    Info.ViewportHeight := MaxInt;
    Info.ViewportWidth := -5;
    Frames.TakeFrame(Info, Damage);
    Frames.Shift(1.0e300, 7);
    Frames.Paint(Canvas, 100, 100);
    Frames.Shift(-1.0e300, 8);
    Frames.Paint(Canvas, 100, 100);
    Check(True, 'scrolling: sizes that are not numbers do no harm');
    FreeSurface(View);
  finally
    Frames.Free;
  end;
end;

{ A renderer busy while the wheel turns five times: the browser moves
  the last frame; the renderer then handles three of the steps and
  presents a frame, later the other two. Every picture shown must be
  the document where the wheel took it, or the page's background where
  nothing is known yet, never a frame moved by steps it already made. }
procedure CheckPartlyHandledScrolling;
const
  Background = TColor($FF336699);
  ViewRows = 100;
  StepPixels = 30;
var
  Frames: TRemoteFrames;
  Section: TFakeSection;
  Info: TIpcFrameInfo;
  Damage: TRectangle;
  View: TSurface;
  Canvas: TCanvas;
  Step: Integer;
  Scrolled: Double;

  { The renderer paints the document at Scroll (row R is document row
    Scroll + R, told apart by its colour) or, with Painted False, sends
    a frame with no damage. }
  procedure Present(Scroll: Double; Handled: LongWord; Painted: Boolean);
  var
    SectionCanvas: TCanvas;
    Row: LongInt;
  begin
    if Painted then
    begin
      BeginCanvas(SectionCanvas, Section.Surface);
      for Row := 0 to ViewRows - 1 do
        FillRectangle(SectionCanvas, MakeRectangle(0, Row, 100, 1),
          TColor($FF000000 or LongWord(Round(Scroll) + Row)));
    end;
    Info := FrameOf(1, 100, ViewRows);
    Info.ViewportWidth := 100;
    Info.DocumentHeight := 1000;
    Info.ScrollY := Scroll;
    Info.InputHandled := Handled;
    Info.BackgroundColor := Background;
    if not Painted then
    begin
      Info.DamageRight := 0;
      Info.DamageBottom := 0;
    end;
    Frames.TakeFrame(Info, Damage);
  end;

  { The view shows the document from row Target down where it is known
    (painted at Known), the background below. }
  function Shows(Target, Known: Double): Boolean;
  var
    Row: LongInt;
    Expected: TColor;
  begin
    BeginCanvas(Canvas, View);
    Frames.Paint(Canvas, 100, ViewRows);
    for Row := 0 to ViewRows - 1 do
    begin
      if Target + Row < Known + ViewRows then
        Expected := TColor($FF000000 or LongWord(Round(Target) + Row))
      else
        Expected := Background;
      if SurfaceLine(View, Row)[10] <> Expected then
      begin
        WriteLn('row ', Row, ' shows ', HexStr(SurfaceLine(View, Row)[10], 8), ', not ', HexStr(Expected, 8));
        Exit(False);
      end;
    end;
    Result := True;
  end;

begin
  Frames := TRemoteFrames.Create;
  try
    Check(NewSection(100, ViewRows, ColorWhite, Section), 'partly handled: a section');
    Check(CreateSurface(View, 100, ViewRows, ColorBlack), 'partly handled: a view');
    Frames.TakeSurface(1, Section, Section.Surface);
    Present(0, 10, True);
    { Busy: five steps, inputs 11 to 15. }
    for Step := 1 to 5 do
      Frames.Shift(StepPixels, LongWord(10 + Step));
    Check(Shows(150, 0), 'partly handled: the last frame moved by the five steps, the background below it');
    { Three steps handled. }
    Scrolled := 3 * StepPixels;
    Present(Scrolled, 13, True);
    Check(RectangleHeight(Damage) = ViewRows, 'partly handled: a frame while scrolling is shown whole');
    Check(Frames.ScrollShift = 2 * StepPixels, 'partly handled: moved by the two steps it lacks (' +
      FloatToStr(Frames.ScrollShift) + ')');
    Check(Shows(150, Scrolled), 'partly handled: the document where the wheel took it');
    { The rest handled. }
    Present(5 * StepPixels, 15, True);
    Check(Frames.ScrollShift = 0, 'partly handled: the frame that handled every step takes over');
    Check(Shows(150, 150), 'partly handled: and shows the document there');
    { Busy again at the end of the document: a step down moves nothing;
      one up does, and the renderer handles it and says so with a frame
      that has no damage. }
    Present(900, 15, True);
    Frames.Shift(StepPixels, 16);
    Check(Frames.ScrollShift = 0, 'partly handled: nothing to move at the end of the document');
    Frames.Shift(-StepPixels, 17);
    Check(Frames.ScrollShift = -StepPixels, 'partly handled: up again');
    Present(900, 17, False);
    Check(Frames.ScrollShift = 0, 'partly handled: an empty frame that handled the input ends the moving');
    Check(Shows(900, 900), 'partly handled: the frame as it was');
    FreeSurface(View);
  finally
    Frames.Free;
  end;
end;

{ The renderer replaces and resizes its surface at random while the
  browser side scrolls, takes frames and paints. }
procedure FuzzFrames;
var
  Frames: TRemoteFrames;
  Section: TFakeSection;
  CurrentId, NextId: LongWord;
  CurrentWidth, CurrentHeight: LongInt;
  Info: TIpcFrameInfo;
  Damage: TRectangle;
  View: TSurface;
  Canvas: TCanvas;
  Step, Choice, ViewWidth, ViewHeight, Sequence, Taken: LongInt;
  Clean: Boolean;
begin
  RandSeed := 20261124;
  Frames := TRemoteFrames.Create;
  View := Default(TSurface);
  CurrentId := 0;
  NextId := 1;
  CurrentWidth := 0;
  CurrentHeight := 0;
  Sequence := 0;
  Taken := 0;
  Clean := True;
  try
    for Step := 1 to 20000 do
    begin
      Choice := Random(100);
      if Choice < 8 then
      begin
        { A new size (or the same again): a new section. }
        CurrentWidth := 1 + Random(300);
        CurrentHeight := 1 + Random(200);
        if NewSection(CurrentWidth, CurrentHeight, TColor($FF000000 or LongWord(Random($FFFFFF))) and
          not TColor($00010000), Section) then
        begin
          CurrentId := NextId;
          Inc(NextId);
          Frames.TakeSurface(CurrentId, Section, Section.Surface);
        end;
      end
      else if Choice < 10 then
      begin
        Frames.TakeSurface(0, nil, Default(TSurface));
        CurrentId := 0;
      end
      else if Choice < 50 then
      begin
        { A frame: mostly of the current surface, sometimes of an old
          one, too large, or with damage and sizes anywhere. }
        Info := FrameOf(CurrentId, CurrentWidth, CurrentHeight);
        case Random(6) of
          0: Info.SurfaceId := LongWord(Random(NextId + 2));
          1: begin
               Info.Width := CurrentWidth + Random(3) - 1;
               Info.Height := CurrentHeight + Random(3) - 1;
             end;
          2: begin
               Info.DamageLeft := Random(1000) - 500;
               Info.DamageTop := Random(1000) - 500;
               Info.DamageRight := Random(1000) - 500;
               Info.DamageBottom := Random(1000) - 500;
             end;
          3: begin
               Info.ViewportWidth := Random(2000) - 1000;
               Info.ViewportHeight := Random(2000) - 1000;
               Info.ScrollY := (Random(2000) - 1000) * 1000.0;
               Info.DocumentHeight := (Random(2000) - 1000) * 1000.0;
             end;
        end;
        Info.InputHandled := LongWord(Max(0, Sequence - Random(3)));
        if Frames.TakeFrame(Info, Damage) then
          Inc(Taken);
      end
      else if Choice < 75 then
      begin
        Inc(Sequence);
        Frames.Shift((Random(2000) - 1000) * 1.0, LongWord(Sequence));
      end
      else if Choice < 80 then
        Frames.InputHandled(LongWord(Max(0, Sequence - Random(2))))
      else if Choice < 82 then
        Frames.Restart
      else
      begin
        { The view painted, at a size of its own (a resize on the way). }
        if (View.Pixels = nil) or (Random(10) = 0) then
        begin
          FreeSurface(View);
          ViewWidth := 1 + Random(320);
          ViewHeight := 1 + Random(220);
          CreateSurface(View, ViewWidth, ViewHeight, ColorBlack);
        end;
        BeginCanvas(Canvas, View);
        Frames.Paint(Canvas, View.Width, View.Height);
        if Clean and SurfaceHas(View, Poison) then
        begin
          Clean := False;
          Check(False, 'frames fuzz: a replaced section was shown at step ' + IntToStr(Step));
        end;
      end;
    end;
    Check(Clean, 'frames fuzz: replaced sections are never read');
    Check(Taken > 1000, 'frames fuzz: frames were taken (' + IntToStr(Taken) + ')');
  finally
    FreeSurface(View);
    Frames.Free;
  end;
end;

procedure FreeSections;
var
  Index: Integer;
begin
  for Index := 0 to High(Sections) do
    FreeSurface(Sections[Index]);
  Sections := nil;
end;

{ A frame with a display port (50 rows above and below a 100-row
  viewport, below the 100-row picture) and a fixed layer: moved, the
  view shows the port's rows, the fixed box where it was, and the
  background only past the port; a port that does not fit is ignored. }
procedure CheckDisplayPort;
const
  Margin = 50;
  PortTop = 100;
  FixedTop = PortTop + 100 + 2 * Margin;
  Fixed = TColor($FF00AA00);
var
  Frames: TRemoteFrames;
  Section: TFakeSection;
  Info: TIpcFrameInfo;
  Damage: TRectangle;
  View: TSurface;
  Canvas, Paint: TCanvas;
  Y: LongInt;
begin
  Frames := TRemoteFrames.Create;
  try
    Check(NewSection(100, FixedTop + 100, ColorWhite, Section), 'display port: a section');
    BeginCanvas(Paint, Section.Surface);
    { The port's row R shows document row R - Margin + 300 (the viewport
      at 300); the fixed layer is transparent but for rows 0 to 9. }
    for Y := 0 to 100 + 2 * Margin - 1 do
      FillRectangle(Paint, MakeRectangle(0, PortTop + Y, 100, 1), TColor($FF000000 or LongWord(Y)));
    for Y := 0 to 99 do
      FillDWord(SurfaceLine(Section.Surface, FixedTop + Y)^, 100, 0);
    FillRectangle(Paint, MakeRectangle(0, FixedTop, 90, 10), Fixed);
    Frames.TakeSurface(1, Section, Section.Surface);
    Info := FrameOf(1, 100, 100);
    Info.ViewportWidth := 90;
    Info.ScrollY := 300;
    Info.DocumentHeight := 2000;
    Info.InputHandled := 1;
    Info.PortTop := PortTop;
    Info.PortRows := 100 + 2 * Margin;
    Info.PortMargin := Margin;
    Info.PortDamageTop := 0;
    Info.PortDamageBottom := Info.PortRows;
    Info.FixedTop := FixedTop;
    Info.FixedChanged := True;
    Check(Frames.TakeFrame(Info, Damage), 'display port: a frame');
    Frames.Shift(30, 2);
    Check(CreateSurface(View, 100, 100, ColorBlack), 'display port: a view');
    BeginCanvas(Canvas, View);
    Frames.Paint(Canvas, 100, 100);
    Check(SurfaceLine(View, 50)[5] = TColor($FF000000 or LongWord(Margin + 50 + 30)),
      'display port: moved down, the port''s rows below the viewport show');
    Check(SurfaceLine(View, 99)[5] = TColor($FF000000 or LongWord(Margin + 99 + 30)),
      'display port: down to the bottom');
    Check(SurfaceLine(View, 5)[5] = Fixed, 'display port: the fixed box stays where it was');
    Frames.Shift(-90, 3);
    Frames.Paint(Canvas, 100, 100);
    Check(SurfaceLine(View, 20)[5] = TColor($FF000000 or LongWord(Margin + 20 - 60)),
      'display port: moved up, the rows above the viewport show');
    Check(SurfaceLine(View, 8)[5] = Fixed, 'display port: the fixed box still where it was');
    Frames.Shift(-40, 4);
    Frames.Paint(Canvas, 100, 100);
    Check(SurfaceLine(View, 50)[5] = TColor($FF000000 or LongWord(Margin + 50 - 100)),
      'display port: further up');
    Check(SurfaceLine(View, 20)[5] = ColorWhite, 'display port: the background past the port');
    { A port reaching past the surface is ignored. }
    Info.InputHandled := 4;
    Info.PortRows := 10000;
    Frames.TakeFrame(Info, Damage);
    Frames.Shift(40, 5);
    Frames.Paint(Canvas, 100, 100);
    Check(SurfaceLine(View, 70)[5] = ColorWhite, 'display port: one past the surface is not used');
    FreeSurface(View);
  finally
    Frames.Free;
  end;
end;

{ A sticky layer (10 rows below the fixed layer): its box at document
  row 280, 10 rows tall, sticking at the top within rows 0 to 400. The
  frame at 300 shows it stuck at the viewport's top; moved further down
  it stays there; moved up to 200 it is back in its place (row 80); at
  395 its containing block's end has pushed it up. }
procedure CheckStickyLayer;
const
  Margin = 50;
  PortTop = 100;
  FixedTop = PortTop + 100 + 2 * Margin;
  StickyTop = FixedTop + 100;
  Sticky = TColor($FFAA0000);
var
  Frames: TRemoteFrames;
  Section: TFakeSection;
  Info: TIpcFrameInfo;
  Damage: TRectangle;
  View: TSurface;
  Canvas, Paint: TCanvas;
  Y: LongInt;
begin
  Frames := TRemoteFrames.Create;
  try
    Check(NewSection(100, StickyTop + 10, ColorWhite, Section), 'sticky layer: a section');
    BeginCanvas(Paint, Section.Surface);
    for Y := 0 to 100 + 2 * Margin - 1 do
      FillRectangle(Paint, MakeRectangle(0, PortTop + Y, 100, 1), TColor($FF000000 or LongWord(Y)));
    FillRectangle(Paint, MakeRectangle(0, StickyTop, 90, 10), Sticky);
    Frames.TakeSurface(1, Section, Section.Surface);
    Info := FrameOf(1, 100, 100);
    Info.ViewportWidth := 90;
    Info.ScrollY := 300;
    Info.DocumentHeight := 2000;
    Info.InputHandled := 1;
    Info.PortTop := PortTop;
    Info.PortRows := 100 + 2 * Margin;
    Info.PortMargin := Margin;
    Info.PortDamageTop := 0;
    Info.PortDamageBottom := Info.PortRows;
    SetLength(Info.StickyLayers, 1);
    Info.StickyLayers[0].SourceTop := StickyTop;
    Info.StickyLayers[0].Width := 90;
    Info.StickyLayers[0].Height := 10;
    Info.StickyLayers[0].Left := 0;
    Info.StickyLayers[0].Top := 0;
    Info.StickyLayers[0].BoxTop := 280;
    Info.StickyLayers[0].BoxHeight := 10;
    Info.StickyLayers[0].LimitTop := 0;
    Info.StickyLayers[0].LimitBottom := 400;
    Info.StickyLayers[0].HasTop := True;
    Info.StickyChanged := True;
    Check(Frames.TakeFrame(Info, Damage), 'sticky layer: a frame');
    Check(CreateSurface(View, 100, 100, ColorBlack), 'sticky layer: a view');
    BeginCanvas(Canvas, View);
    Frames.Shift(30, 2);
    Frames.Paint(Canvas, 100, 100);
    Check((SurfaceLine(View, 5)[5] = Sticky) and (SurfaceLine(View, 12)[5] <> Sticky),
      'sticky layer: moved down, it stays stuck at the top');
    Frames.Shift(-130, 3);
    Frames.Paint(Canvas, 100, 100);
    Check((SurfaceLine(View, 5)[5] <> Sticky) and (SurfaceLine(View, 85)[5] = Sticky) and
      (SurfaceLine(View, 79)[5] <> Sticky), 'sticky layer: moved up, it is back in its place');
    Frames.Shift(195, 4);
    Frames.Paint(Canvas, 100, 100);
    Check((SurfaceLine(View, 2)[5] = Sticky) and (SurfaceLine(View, 6)[5] <> Sticky),
      'sticky layer: its containing block''s end pushes it up');
    { One whose pixels reach past the surface is not shown. }
    Info.InputHandled := 4;
    Info.StickyLayers[0].Height := 1000;
    Frames.TakeFrame(Info, Damage);
    Frames.Shift(-100, 5);
    Frames.Paint(Canvas, 100, 100);
    Check(SurfaceLine(View, 80)[5] <> Sticky, 'sticky layer: one past the surface is not used');
    FreeSurface(View);
  finally
    Frames.Free;
  end;
end;

procedure RunFrameChecks;
begin
  CheckReplacedSurfaces;
  CheckAsyncScrolling;
  CheckDisplayPort;
  CheckStickyLayer;
  CheckPartlyHandledScrolling;
  FuzzFrames;
  FreeSections;
end;

end.
