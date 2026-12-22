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
  Notifications from programs (Windowing.Notifications' ShowNotification:
  the display server passes them on as EventNotificationShown): one at
  a time in a pop-up next to the notification area, in the tooltip's
  colours, with the program's picture, its title in bold, its text
  wrapped, and a close button. It goes after a while
  (DisplayMilliseconds; the pointer resting on it holds it), or when
  closed; a click on it is told to the program (it may bring its window
  forward), and so is its going (Windowing.Shell's AnswerNotification).
  Those that come meanwhile wait their turn. The user can keep a
  program's icon from showing them (Taskbar/Icons: hide): the taskbar
  drops them before they get here. In the outlined look it is a rounded
  card in the menu's colours with the accent along its left side.

  It says "balloon TITLE" when one shows, "balloon-clicked TITLE" and
  "balloon-gone TITLE", and "place balloon X Y" and "place
  balloon-close X Y".
}
unit Desktop.Balloons;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Protocol,
  Controls.Base,
  Controls.Window;

type
  TBalloon = record
    { The server's number for it. }
    Number: LongWord;
    Picture: LongWord;
    Title: string;
    Text: string;
  end;

  TBalloonWindow = class;

  TBalloons = class
  private
    FOwner: TControlWindow;
    FWaiting: array of TBalloon;
    FShown: TBalloonWindow;
    { The one shown last, freed once its own events are over (when the
      next one goes, or with the taskbar). }
    FRetired: TBalloonWindow;
    procedure ShowNext;
    procedure BalloonGone(Window: TBalloonWindow; Clicked: Boolean);
  public
    constructor Create(Owner: TControlWindow);
    destructor Destroy; override;
    { Takes an EventNotificationShown (its section read and closed here). }
    procedure TakeNotification(const Message: TWindowMessage);
    { The same for a notification already read. }
    procedure Add(const Balloon: TBalloon);
  end;

  TBalloonWindow = class(TControlWindow)
  private
    FBalloon: TBalloon;
    FBalloons: TBalloons;
    FLines: TStringArray;
    FHeld: Boolean;
    FCloseHot: Boolean;
    function CloseBox: TRectangle;
    procedure PaintBalloon(Sender: TControl; var Canvas: TCanvas);
    procedure Finish(Clicked: Boolean);
  protected
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
  public
    constructor CreateBalloon(Balloons: TBalloons; AOwner: TControlWindow; const Balloon: TBalloon);
  end;

{ Splits the bytes of a notification into its title and its text. }
procedure SplitNotification(const Content: string; out Title, Text: string);

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Drawing.Colors,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Shell,
  Controls.Text,
  Controls.IconTheme,
  Controls.OutlinedParts,
  Desktop.FlyoutPainting,
  Desktop.SmallPictures,
  Desktop.TaskbarOptions,
  Desktop.TaskbarPlace,
  Desktop.Report;

const
  { Logical units. }
  BalloonWidth = 300;
  Padding = 10;
  IconSize = 32;
  LineHeight = 18;
  DisplayMilliseconds = 8000;
  GoneTimer = 1;

procedure SplitNotification(const Content: string; out Title, Text: string);
var
  LineEnd: LongInt;
begin
  LineEnd := Pos(#10, Content);
  if LineEnd = 0 then
  begin
    Title := Content;
    Text := '';
    Exit;
  end;
  Title := Copy(Content, 1, LineEnd - 1);
  Text := Copy(Content, LineEnd + 1, MaxInt);
end;

{ Text in lines no wider than Width pixels, broken between words (a
  word too long for a line has one of its own). }
function WrapText(const Text: string; Width: LongInt): TStringArray;
var
  Words: TStringArray;
  Line: string;
  Index: LongInt;
  Candidate: string;
  Start: LongInt;
begin
  Result := nil;
  Words := nil;
  Start := 1;
  for Index := 1 to Length(Text) + 1 do
    if (Index > Length(Text)) or (Text[Index] in [' ', #10]) then
    begin
      if Index > Start then
        Insert(Copy(Text, Start, Index - Start), Words, Length(Words));
      Start := Index + 1;
    end;
  Line := '';
  for Index := 0 to High(Words) do
  begin
    if Line = '' then
      Candidate := Words[Index]
    else
      Candidate := Line + ' ' + Words[Index];
    if (Line <> '') and (TextWidth(ControlFace, Candidate) > Width) then
    begin
      Insert(Line, Result, Length(Result));
      Line := Words[Index];
    end
    else
      Line := Candidate;
  end;
  if Line <> '' then
    Insert(Line, Result, Length(Result));
end;

constructor TBalloons.Create(Owner: TControlWindow);
begin
  inherited Create;
  FOwner := Owner;
end;

destructor TBalloons.Destroy;
begin
  FShown.Free;
  FRetired.Free;
  inherited Destroy;
end;

procedure TBalloons.TakeNotification(const Message: TWindowMessage);
var
  Copied: TWindowMessage;
  Section: Int64;
  Bytes: Pointer;
  Content: string;
  Balloon: TBalloon;
begin
  Copied := Message;
  Section := TakeMessageHandle(Copied);
  Content := '';
  if (Section >= 0) and (Message.Width > 0) and (Message.Width <= MaximumNotificationBytes) then
  begin
    Bytes := MapSection(Section, 0, QWord(Message.Width));
    if Bytes <> nil then
    begin
      SetLength(Content, Message.Width);
      Move(Bytes^, Content[1], Message.Width);
      UnmapSection(Bytes);
    end;
  end;
  if Section >= 0 then
    CloseHandle(Section);
  Balloon.Number := LongWord(Message.Value);
  Balloon.Picture := Message.Flags;
  SplitNotification(Content, Balloon.Title, Balloon.Text);
  Add(Balloon);
end;

procedure TBalloons.Add(const Balloon: TBalloon);
begin
  Insert(Balloon, FWaiting, Length(FWaiting));
  if FShown = nil then
    ShowNext;
end;

procedure TBalloons.ShowNext;
var
  Balloon: TBalloon;
begin
  if Length(FWaiting) = 0 then
    Exit;
  Balloon := FWaiting[0];
  Delete(FWaiting, 0, 1);
  FShown := TBalloonWindow.CreateBalloon(Self, FOwner, Balloon);
  FShown.Show;
  FShown.PrepareToReceive;
  SayInfo('balloon ' + Balloon.Title);
  SayPlace('balloon', FShown, FShown.PixelWidth div 2, FShown.PixelHeight div 2);
  SayPlace('balloon-close', FShown, (FShown.CloseBox.Left + FShown.CloseBox.Right) div 2,
    (FShown.CloseBox.Top + FShown.CloseBox.Bottom) div 2);
end;

procedure TBalloons.BalloonGone(Window: TBalloonWindow; Clicked: Boolean);
begin
  if Window <> FShown then
    Exit;
  if Clicked then
  begin
    SayInfo('balloon-clicked ' + Window.FBalloon.Title);
    AnswerNotification(Window.FBalloon.Number, NotificationAnswerClicked);
  end
  else
  begin
    SayInfo('balloon-gone ' + Window.FBalloon.Title);
    AnswerNotification(Window.FBalloon.Number, NotificationAnswerDismissed);
  end;
  FShown := nil;
  Window.Hide;
  { This runs inside the window's own event: it is freed later. }
  FRetired.Free;
  FRetired := Window;
  ShowNext;
end;

constructor TBalloonWindow.CreateBalloon(Balloons: TBalloons; AOwner: TControlWindow; const Balloon: TBalloon);
var
  Height: LongInt;
  Left: LongInt;
  Top: LongInt;
begin
  FBalloon := Balloon;
  FBalloons := Balloons;
  { Measured at the first display's scale, which the taskbar is on. }
  FLines := WrapText(Balloon.Text, Scaled(BalloonWidth - 3 * Padding - IconSize));
  Height := 2 * Padding + LineHeight + 4 + Length(FLines) * LineHeight;
  if Height < IconSize + 2 * Padding then
    Height := IconSize + 2 * Padding;
  PlaceNextToTaskbar(TaskbarBounds, BalloonWidth, Height, Left, Top);
  { At the notification area's end of the taskbar. }
  if IsHorizontal(TaskbarEdge) then
    Left := TaskbarBounds.Right - BalloonWidth - Padding;
  inherited Create('Notification', Left, Top, BalloonWidth, Height,
    WindowTopmost or WindowNoActivate or WindowPopupShape, AOwner);
  Root.OnPaint := @PaintBalloon;
  StartTimer(GoneTimer, DisplayMilliseconds);
end;

function TBalloonWindow.CloseBox: TRectangle;
var
  Side: LongInt;
begin
  Side := Scaled(16);
  Result := MakeRectangle(PixelWidth - Side - Scaled(4), Scaled(4), Side, Side);
end;

procedure TBalloonWindow.PaintBalloon(Sender: TControl; var Canvas: TCanvas);
var
  Box: TRectangle;
  Icon: TRectangle;
  Index: LongInt;
  TextLeft: LongInt;
  Top: LongInt;
  Face: TColor;
  TextColor: TColor;
begin
  Box := MakeRectangle(0, 0, PixelWidth, PixelHeight);
  if Theme.OutlinedLook then
  begin
    Face := Theme.Menu;
    TextColor := Theme.MenuText;
    FillRectangle(Canvas, Box, Face);
    FillRoundedBox(Canvas, MakeRectangle(Scaled(3), Scaled(Padding), Scaled(3), PixelHeight - 2 * Scaled(Padding)),
      Scaled(1), Theme.Accent);
  end
  else
  begin
    Face := Theme.Tooltip;
    TextColor := Theme.TooltipText;
    FillRectangle(Canvas, Box, Face);
    DrawRectangleOutline(Canvas, Box, TextColor);
  end;
  Icon := MakeRectangle(Scaled(Padding), Scaled(Padding), Scaled(IconSize), Scaled(IconSize));
  DrawNotificationPicture(Canvas, FBalloon.Picture, Icon);
  TextLeft := Icon.Right + Scaled(Padding);
  DrawTextInBox(Canvas, ControlBoldFace, FBalloon.Title, MakeRectangle(TextLeft, Scaled(Padding),
    CloseBox.Left - TextLeft, Scaled(LineHeight)), AlignTextLeft, TextColor);
  Top := Scaled(Padding + LineHeight + 4);
  for Index := 0 to High(FLines) do
    DrawTextInBox(Canvas, ControlFace, FLines[Index], MakeRectangle(TextLeft, Top + Index * Scaled(LineHeight),
      PixelWidth - TextLeft - Scaled(Padding), Scaled(LineHeight)), AlignTextLeft, TextColor);
  Icon := InflateRectangle(CloseBox, -Scaled(2));
  if FCloseHot and Theme.OutlinedLook then
    DrawOutlinedFlatPart(Canvas, CloseBox, PartStateHot, False)
  else if FCloseHot then
    FillRectangle(Canvas, CloseBox, MixColors(Face, TextColor, 48));
  if not DrawThemeIcon(Canvas, 'action-close', Icon) then
    DrawRectangleOutline(Canvas, Icon, TextColor);
  DrawFlyoutOutline(Canvas, Box);
end;

procedure TBalloonWindow.Finish(Clicked: Boolean);
begin
  StopTimer(GoneTimer);
  FBalloons.BalloonGone(Self, Clicked);
end;

procedure TBalloonWindow.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Hot: Boolean;
begin
  inherited PointerMove(X, Y, Buttons);
  { Held while the pointer is on it. }
  if not FHeld then
  begin
    FHeld := True;
    StopTimer(GoneTimer);
  end;
  Hot := RectangleContainsPoint(CloseBox, X, Y);
  if Hot <> FCloseHot then
  begin
    FCloseHot := Hot;
    Invalidate;
  end;
end;

procedure TBalloonWindow.PointerLeave;
begin
  inherited PointerLeave;
  FHeld := False;
  FCloseHot := False;
  Invalidate;
  StartTimer(GoneTimer, DisplayMilliseconds div 2);
end;

procedure TBalloonWindow.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  inherited PointerUp(X, Y, Button);
  if Button <> ButtonLeft then
    Exit;
  Finish(not RectangleContainsPoint(CloseBox, X, Y));
end;

procedure TBalloonWindow.TimerFired(TimerId: LongWord);
begin
  if TimerId = GoneTimer then
    Finish(False);
end;

procedure TBalloonWindow.CloseRequested;
begin
  Finish(False);
end;

end.
