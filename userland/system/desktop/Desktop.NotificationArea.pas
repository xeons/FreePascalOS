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
  The notification area at the taskbar's end: a sunken panel with the
  programs' notification icons (Windowing.Notifications; the display
  server passes them on as EventNotificationIconChanged) and the clock.

  Icons stand in the order they came; the ones the user chose to hide
  (Taskbar/Icons in the settings: hide, or show only its notifications;
  Desktop.TaskbarSettings) are behind a chevron before the others, which
  opens them in a pop-up (OnChevronClicked). Along a vertical taskbar
  the icons wrap into rows, the clock below them. An icon's tooltip is
  its hint (HintAt), which the taskbar window's hints show when the
  pointer rests on it (Controls.Hints); a click on an icon is told
  (OnIconClicked, with the button: the volume's opens the volume
  control, the network's the list of interfaces, a program's is passed
  to the program), a click on the clock too (OnClockClicked: the
  calendar). Changes are said on the standard output ("notification N
  TEXT", "notification-gone N"). In the outlined look it is flat on the
  taskbar, the chevron, icon or clock under the pointer on a soft
  rounded face.
}
unit Desktop.NotificationArea;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Protocol,
  Windowing.WindowIcons,
  Controls.Base,
  Desktop.TaskbarOptions;

type
  TNotificationIcon = record
    { The server's number for it. }
    Number: LongWord;
    Picture: LongWord;
    Tooltip: string;
    { The program's own picture (NotificationPictureCustom) and the
      version the server gave with it. }
    Image: TIconPicture;
    ImageVersion: LongWord;
    { Its program's process and its own number for it, and the key the
      user's choice about it is kept by (program.number). }
    ProcessId: QWord;
    ProgramCode: LongWord;
    Key: string;
    Visibility: TIconVisibility;
  end;
  TNotificationIcons = array of TNotificationIcon;

  TNotificationArea = class;
  TIconClickEvent = procedure(Sender: TNotificationArea; Index: LongInt; Button: LongWord) of object;

  TNotificationArea = class(TControl)
  private
    FIcons: TNotificationIcons;
    FClock: string;
    FClockDate: string;
    FSmallButtons: Boolean;
    FVertical: Boolean;
    FOnIconClicked: TIconClickEvent;
    FOnClockClicked: TControlEvent;
    FOnChevronClicked: TControlEvent;
    FClicked: LongInt;
    FHotPart: LongInt;
    function GetIconCount: LongInt;
    function GetIcon(Index: LongInt): TNotificationIcon;
    function IconAt(X, Y: LongInt): LongInt;
    function ShownPlace(Index: LongInt): LongInt;
    function ShownCount: LongInt;
    function IconsPerRow: LongInt;
    procedure RemoveIcon(Index: LongInt);
    function ShowsDate: Boolean;
    function PartAt(X, Y: LongInt): LongInt;
    function PartBounds(Part: LongInt): TRectangle;
    procedure PaintOutlinedFace(var Canvas: TCanvas);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerLeave; override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
  public
    constructor Create(AParent: TControl); override;
    { Takes an EventNotificationIconChanged; ProgramName is the name of
      the icon's program. }
    procedure TakeChange(const Message: TWindowMessage; const ProgramName: string);
    procedure SetClock(const TimeText: string);
    { The user's choices changed: each icon's is read again. }
    procedure ReadVisibility;
    { The width it wants for its icons and the clock (logical units). }
    function PreferredWidth: LongInt;
    { Laid out along a vertical taskbar Width wide: the height it wants. }
    function PreferredHeight(Width: LongInt): LongInt;
    function HasHiddenIcons: Boolean;
    { Icon Index's place (empty when hidden), the chevron's and the
      clock's, in the control's pixels. }
    function IconBounds(Index: LongInt): TRectangle;
    function ChevronBounds: TRectangle;
    function ClockBounds: TRectangle;
    function IndexOfNumber(Number: LongWord): LongInt;
    property IconCount: LongInt read GetIconCount;
    property Icons[Index: LongInt]: TNotificationIcon read GetIcon;
    property Clock: string read FClock;
    property Vertical: Boolean read FVertical write FVertical;
    { On a taskbar with small buttons the clock shows only the time; on
      one with large buttons (horizontal) the date under it. }
    property SmallButtons: Boolean read FSmallButtons write FSmallButtons;
    { An icon's tooltip, about the icon. }
    function HintAt(X, Y: LongInt; out Area: TRectangle): string; override;
    { The icon clicked last (for OnIconClicked). }
    property Clicked: LongInt read FClicked;
    property OnIconClicked: TIconClickEvent read FOnIconClicked write FOnIconClicked;
    property OnClockClicked: TControlEvent read FOnClockClicked write FOnClockClicked;
    property OnChevronClicked: TControlEvent read FOnChevronClicked write FOnChevronClicked;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Notifications,
  Drawing.Surfaces,
  Controls.Text,
  Controls.OutlinedParts,
  Desktop.SmallPictures,
  Desktop.TaskbarSettings,
  Desktop.TaskbarOptionStore,
  Desktop.Clock,
  Desktop.Report;

const
  { Logical units. }
  { A notification icon and the room between two (Desktop.TaskbarMetrics:
    16 in 24 units each). }
  IconSize = 16;
  IconGap = 8;
  Padding = 6;
  ChevronWidth = 14;
  ClockRowHeight = 22;
  { The parts the pointer can be over (PartAt): besides an icon's index,
    none, the chevron and the clock. }
  NoPart = -3;
  ChevronPart = -2;
  ClockPart = -1;

constructor TNotificationArea.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FHotPart := NoPart;
end;

function TNotificationArea.GetIconCount: LongInt;
begin
  Result := Length(FIcons);
end;

function TNotificationArea.GetIcon(Index: LongInt): TNotificationIcon;
begin
  Result := FIcons[Index];
end;

function TNotificationArea.HasHiddenIcons: Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(FIcons) do
    if FIcons[Index].Visibility <> IconShown then
      Exit(True);
  Result := False;
end;

function TNotificationArea.ShownCount: LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(FIcons) do
    if FIcons[Index].Visibility = IconShown then
      Inc(Result);
end;

{ Its place among the shown icons, or -1 when hidden. }
function TNotificationArea.ShownPlace(Index: LongInt): LongInt;
var
  Before: LongInt;
begin
  if FIcons[Index].Visibility <> IconShown then
    Exit(-1);
  Result := 0;
  for Before := 0 to Index - 1 do
    if FIcons[Before].Visibility = IconShown then
      Inc(Result);
end;

function TNotificationArea.IndexOfNumber(Number: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FIcons) do
    if FIcons[Index].Number = Number then
      Exit(Index);
  Result := -1;
end;

function ChevronRoom(Hidden: Boolean): LongInt;
begin
  if Hidden then
    Result := ChevronWidth + IconGap
  else
    Result := 0;
end;

function TNotificationArea.ShowsDate: Boolean;
begin
  Result := not FSmallButtons and not FVertical;
end;

function TNotificationArea.PreferredWidth: LongInt;
var
  ClockWidth: LongInt;
  DateWidth: LongInt;
begin
  ClockWidth := PixelsToLogicalCeiling(TextWidth(ControlFace, WidestClockText));
  if ShowsDate then
  begin
    DateWidth := PixelsToLogicalCeiling(TextWidth(ControlFace, WidestClockDateText));
    if DateWidth > ClockWidth then
      ClockWidth := DateWidth;
    Inc(ClockWidth, 2 * Padding);
  end;
  Result := Padding + ChevronRoom(HasHiddenIcons) + ShownCount * (IconSize + IconGap) + ClockWidth + Padding;
end;

function TNotificationArea.IconsPerRow: LongInt;
begin
  Result := (Unscaled(RectangleWidth(PixelBounds)) - 2 * Padding + IconGap) div (IconSize + IconGap);
  if Result < 1 then
    Result := 1;
end;

function TNotificationArea.PreferredHeight(Width: LongInt): LongInt;
var
  PerRow: LongInt;
  Count: LongInt;
begin
  PerRow := (Width - 2 * Padding + IconGap) div (IconSize + IconGap);
  if PerRow < 1 then
    PerRow := 1;
  Count := ShownCount;
  if HasHiddenIcons then
    Inc(Count);
  Result := Padding + ((Count + PerRow - 1) div PerRow) * (IconSize + IconGap) + ClockRowHeight + Padding div 2;
end;

function TNotificationArea.ChevronBounds: TRectangle;
begin
  if not HasHiddenIcons then
    Exit(MakeRectangle(0, 0, 0, 0));
  if FVertical then
    Result := MakeRectangle(Scaled(Padding), Scaled(Padding), Scaled(IconSize), Scaled(IconSize))
  else
    Result := MakeRectangle(Scaled(Padding), (RectangleHeight(PixelBounds) - Scaled(IconSize)) div 2,
      Scaled(ChevronWidth), Scaled(IconSize));
end;

function TNotificationArea.IconBounds(Index: LongInt): TRectangle;
var
  Place: LongInt;
begin
  Place := ShownPlace(Index);
  if Place < 0 then
    Exit(MakeRectangle(0, 0, 0, 0));
  if FVertical then
  begin
    { After the chevron, in rows. }
    if HasHiddenIcons then
      Inc(Place);
    Exit(MakeRectangle(Scaled(Padding + (Place mod IconsPerRow) * (IconSize + IconGap)),
      Scaled(Padding + (Place div IconsPerRow) * (IconSize + IconGap)), Scaled(IconSize), Scaled(IconSize)));
  end;
  Result := MakeRectangle(Scaled(Padding + ChevronRoom(HasHiddenIcons) + Place * (IconSize + IconGap)),
    (RectangleHeight(PixelBounds) - Scaled(IconSize)) div 2, Scaled(IconSize), Scaled(IconSize));
end;

function TNotificationArea.ClockBounds: TRectangle;
var
  Left: LongInt;
begin
  if FVertical then
    Exit(MakeRectangle(0, RectangleHeight(PixelBounds) - Scaled(ClockRowHeight), RectangleWidth(PixelBounds),
      Scaled(ClockRowHeight)));
  Left := Scaled(Padding + ChevronRoom(HasHiddenIcons) + ShownCount * (IconSize + IconGap));
  Result := MakeRectangle(Left, 0, RectangleWidth(PixelBounds) - Left - Scaled(Padding), RectangleHeight(PixelBounds));
end;

function TNotificationArea.IconAt(X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FIcons) do
    if (FIcons[Index].Visibility = IconShown) and RectangleContainsPoint(IconBounds(Index), X, Y) then
      Exit(Index);
  Result := -1;
end;

function TNotificationArea.HintAt(X, Y: LongInt; out Area: TRectangle): string;
var
  Index: LongInt;
begin
  Area := MakeRectangle(0, 0, 0, 0);
  Result := '';
  if RectangleContainsPoint(ChevronBounds, X, Y) then
  begin
    Area := ChevronBounds;
    Exit('Show hidden icons');
  end;
  Index := IconAt(X, Y);
  if Index < 0 then
    Exit;
  Area := IconBounds(Index);
  Result := FIcons[Index].Tooltip;
end;

procedure TNotificationArea.SetClock(const TimeText: string);
var
  Date: string;
begin
  Date := ClockDateText;
  if (TimeText = FClock) and (Date = FClockDate) then
    Exit;
  FClockDate := Date;
  FClock := TimeText;
  Say('clock ' + TimeText);
  Invalidate;
end;

procedure TNotificationArea.RemoveIcon(Index: LongInt);
begin
  Say(Format('notification-gone %u', [FIcons[Index].Number]));
  Delete(FIcons, Index, 1);
end;

procedure TNotificationArea.TakeChange(const Message: TWindowMessage; const ProgramName: string);
var
  Index: LongInt;
begin
  Index := IndexOfNumber(Message.Code);
  if Message.Value = 0 then
  begin
    if Index >= 0 then
      RemoveIcon(Index);
    Invalidate;
    Exit;
  end;
  if Index < 0 then
  begin
    Index := Length(FIcons);
    SetLength(FIcons, Index + 1);
    FIcons[Index].Number := Message.Code;
    FIcons[Index].ProcessId := QWord(LongWord(Message.Width));
    FIcons[Index].ProgramCode := LongWord(Message.Height);
    FIcons[Index].Key := NotificationIconKey(ProgramName, FIcons[Index].ProgramCode);
    FIcons[Index].Visibility := ReadIconVisibility(FIcons[Index].Key);
  end;
  FIcons[Index].Picture := Message.Flags;
  FIcons[Index].Tooltip := MessageText(Message);
  { Its own picture, asked for again whenever it is new. }
  if (Message.Flags = NotificationPictureCustom) and
     ((FIcons[Index].Image.Width = 0) or (FIcons[Index].ImageVersion <> LongWord(Message.Left))) then
  begin
    FIcons[Index].ImageVersion := LongWord(Message.Left);
    DescribeNotificationIconPicture(Message.Code, FIcons[Index].Image);
  end;
  SayInfo(Format('notification %u %s', [Message.Code, FIcons[Index].Tooltip]));
  Invalidate;
end;

procedure TNotificationArea.ReadVisibility;
var
  Index: LongInt;
begin
  for Index := 0 to High(FIcons) do
    FIcons[Index].Visibility := ReadIconVisibility(FIcons[Index].Key);
  Invalidate;
end;

{ A small arrow pointing away from the taskbar's edge: the hidden icons. }
procedure DrawChevron(const Canvas: TCanvas; const Box: TRectangle);
var
  Middle: LongInt;
  Row: LongInt;
  Rows: LongInt;
  Top: LongInt;
begin
  Rows := RectangleHeight(Box) div 4;
  if Rows < 2 then
    Rows := 2;
  Middle := (Box.Left + Box.Right) div 2;
  Top := (Box.Top + Box.Bottom) div 2 - Rows div 2;
  for Row := 0 to Rows - 1 do
    FillRectangle(Canvas, MakeRectangle(Middle - Row, Top + Row, 2 * Row + 1, 1), Theme.TrayText);
end;

function TNotificationArea.PartAt(X, Y: LongInt): LongInt;
begin
  if RectangleContainsPoint(ChevronBounds, X, Y) then
    Exit(ChevronPart);
  if RectangleContainsPoint(ClockBounds, X, Y) then
    Exit(ClockPart);
  Result := IconAt(X, Y);
  if Result < 0 then
    Result := NoPart;
end;

{ The face a part lights up on: a little round an icon or the chevron,
  the clock's box a little inside the area's height. }
function TNotificationArea.PartBounds(Part: LongInt): TRectangle;
var
  Around: LongInt;
begin
  Around := Scaled(IconGap) div 2;
  case Part of
    NoPart:
      Result := MakeRectangle(0, 0, 0, 0);
    ChevronPart:
      Result := InflateRectangle(ChevronBounds, Around);
    ClockPart:
      begin
        Result := ClockBounds;
        Result.Left := Result.Left - Around;
        Result.Right := Result.Right + Around;
        Result.Top := Result.Top + Scaled(1);
        Result.Bottom := Result.Bottom - Scaled(1);
      end;
  else
    Result := InflateRectangle(IconBounds(Part), Around);
  end;
end;

procedure TNotificationArea.PaintOutlinedFace(var Canvas: TCanvas);
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)),
    Theme.TrayFace);
  if FHotPart <> NoPart then
    DrawOutlinedFlatPart(Canvas, PartBounds(FHotPart), PartStateHot, False);
end;

procedure TNotificationArea.Paint(var Canvas: TCanvas);
var
  Line: LongInt;
  Box: TRectangle;
  Index: LongInt;
  ClockBox: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if Theme.OutlinedLook then
    PaintOutlinedFace(Canvas)
  else
  begin
    FillRectangle(Canvas, Box, Theme.TrayFace);
    DrawEdge(Canvas, Box, Theme.Shadow, Theme.Highlight);
  end;
  if HasHiddenIcons then
    DrawChevron(Canvas, ChevronBounds);
  for Index := 0 to High(FIcons) do
    if FIcons[Index].Visibility = IconShown then
      if (FIcons[Index].Picture = NotificationPictureCustom) and (FIcons[Index].Image.Width > 0) then
        DrawSurfaceStretched(Canvas, SurfaceOnPixels(@FIcons[Index].Image.Pixels[0], FIcons[Index].Image.Width,
          FIcons[Index].Image.Height, FIcons[Index].Image.Width * 4), MakeRectangle(0, 0, FIcons[Index].Image.Width,
          FIcons[Index].Image.Height), IconBounds(Index), True)
      else
        DrawNotificationPicture(Canvas, FIcons[Index].Picture, IconBounds(Index));
  ClockBox := ClockBounds;
  if ShowsDate then
  begin
    { The time over the date, both centred. }
    Line := RectangleHeight(ClockBox) div 2;
    DrawTextInBox(Canvas, ControlFace, FClock, MakeRectangle(ClockBox.Left, ClockBox.Top + Scaled(1),
      RectangleWidth(ClockBox), Line), AlignTextCenter, Theme.TrayText);
    DrawTextInBox(Canvas, ControlFace, FClockDate, MakeRectangle(ClockBox.Left, ClockBox.Top + Line - Scaled(1),
      RectangleWidth(ClockBox), Line), AlignTextCenter, Theme.TrayText);
  end
  else if FVertical then
    DrawTextInBox(Canvas, ControlFace, FClock, ClockBox, AlignTextCenter, Theme.TrayText)
  else
    DrawTextInBox(Canvas, ControlFace, FClock, ClockBox, AlignTextRight, Theme.TrayText);
end;

procedure TNotificationArea.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Part: LongInt;
begin
  Part := PartAt(X, Y);
  if Part = FHotPart then
    Exit;
  FHotPart := Part;
  if Theme.OutlinedLook then
    Invalidate;
end;

procedure TNotificationArea.PointerLeave;
begin
  if FHotPart = NoPart then
    Exit;
  FHotPart := NoPart;
  if Theme.OutlinedLook then
    Invalidate;
end;

procedure TNotificationArea.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if not (Button in [ButtonLeft, ButtonRight, ButtonMiddle]) then
    Exit;
  if RectangleContainsPoint(ChevronBounds, X, Y) then
  begin
    if (Button = ButtonLeft) and Assigned(FOnChevronClicked) then
      FOnChevronClicked(Self);
    Exit;
  end;
  if RectangleContainsPoint(ClockBounds, X, Y) then
  begin
    if (Button = ButtonLeft) and Assigned(FOnClockClicked) then
      FOnClockClicked(Self);
    Exit;
  end;
  FClicked := IconAt(X, Y);
  if (FClicked >= 0) and Assigned(FOnIconClicked) then
    FOnIconClicked(Self, FClicked, Button);
end;

end.
