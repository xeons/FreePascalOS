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
  The hidden notification icons, which the chevron in the notification
  area opens: a pop-up with them in rows of four and Customize..., which
  opens the choices about every icon (OnCustomize). A click on an icon
  is told as a click in the notification area would be (OnIconClicked,
  with the icon's index there). The pointer resting on one shows its
  tooltip.

  It says "notification-overflow N" when it opens and "place
  overflow-N X Y" for each icon (N: the server's number), "place
  overflow-customize X Y" for the link.
}
unit Desktop.NotificationOverflow;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Window,
  Controls.Popups,
  Desktop.NotificationArea;

type
  TOverflowIconEvent = procedure(Index: LongInt; Button: LongWord) of object;
  TOverflowEvent = procedure of object;

  TNotificationOverflow = class(TPopupWindow)
  private
    { The indexes in the notification area of the icons shown. }
    FIndexes: array of LongInt;
    FIcons: TNotificationIcons;
    FHot: LongInt;
    FOnIconClicked: TOverflowIconEvent;
    FOnCustomize: TOverflowEvent;
    function CellBounds(Place: LongInt): TRectangle;
    function CustomizeBounds: TRectangle;
    function PlaceAt(X, Y: LongInt): LongInt;
    procedure PaintIcons(Sender: TControl; var Canvas: TCanvas);
  protected
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure KeyDown(Code, Character, Modifiers: LongWord); override;
  public
    { The hidden icons of Area, opening from (X, Y) of the screen. }
    constructor CreateOverflow(AOwner: TControlWindow; Area: TNotificationArea; X, Y: LongInt);
    procedure Open;
    property OnIconClicked: TOverflowIconEvent read FOnIconClicked write FOnIconClicked;
    property OnCustomize: TOverflowEvent read FOnCustomize write FOnCustomize;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.OutlinedParts,
  Desktop.TaskbarOptions,
  Desktop.TaskbarPlace,
  Desktop.SmallPictures,
  Desktop.Report,
  Controls.Keys;

const
  { Logical units. }
  PerRow = 4;
  Cell = 28;
  IconSize = 16;
  Padding = 6;
  LinkHeight = 24;

constructor TNotificationOverflow.CreateOverflow(AOwner: TControlWindow; Area: TNotificationArea; X, Y: LongInt);
var
  Index: LongInt;
  Rows: LongInt;
  Width: LongInt;
  Height: LongInt;
  Left: LongInt;
  Top: LongInt;
begin
  FHot := -1;
  for Index := 0 to Area.IconCount - 1 do
    if Area.Icons[Index].Visibility <> IconShown then
    begin
      Insert(Index, FIndexes, Length(FIndexes));
      Insert(Area.Icons[Index], FIcons, Length(FIcons));
    end;
  Rows := (Length(FIndexes) + PerRow - 1) div PerRow;
  if Rows < 1 then
    Rows := 1;
  Width := PerRow * Cell + 2 * Padding;
  if Width < 120 then
    Width := 120;
  Height := Rows * Cell + LinkHeight + 2 * Padding;
  PlaceNextToTaskbarAt(X, Y, Width, Height, Left, Top);
  inherited CreatePopup(AOwner, Left, Top, Width, Height);
  Root.OnPaint := @PaintIcons;
end;

function TNotificationOverflow.CellBounds(Place: LongInt): TRectangle;
begin
  Result := MakeRectangle(Scaled(Padding + (Place mod PerRow) * Cell), Scaled(Padding + (Place div PerRow) * Cell),
    Scaled(Cell), Scaled(Cell));
end;

function TNotificationOverflow.CustomizeBounds: TRectangle;
begin
  Result := MakeRectangle(Scaled(Padding), PixelHeight - Scaled(Padding + LinkHeight), PixelWidth - 2 * Scaled(Padding),
    Scaled(LinkHeight));
end;

function TNotificationOverflow.PlaceAt(X, Y: LongInt): LongInt;
var
  Place: LongInt;
begin
  for Place := 0 to High(FIndexes) do
    if RectangleContainsPoint(CellBounds(Place), X, Y) then
      Exit(Place);
  Result := -1;
end;

procedure TNotificationOverflow.PaintIcons(Sender: TControl; var Canvas: TCanvas);
var
  Place: LongInt;
  Box: TRectangle;
  Icon: TRectangle;
  Side: LongInt;
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), Theme.TrayFace);
  if not Theme.OutlinedLook then
    DrawBevel(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), RaisedThemeBevel);
  Side := Scaled(IconSize);
  for Place := 0 to High(FIcons) do
  begin
    Box := CellBounds(Place);
    if (Place = FHot) and Theme.OutlinedLook then
      DrawOutlinedFlatPart(Canvas, Box, PartStateHot, False)
    else if Place = FHot then
      FillRectangle(Canvas, Box, MixColors(Theme.TrayFace, Theme.Selection, 64));
    Icon := MakeRectangle(Box.Left + (RectangleWidth(Box) - Side) div 2, Box.Top + (RectangleHeight(Box) - Side) div 2,
      Side, Side);
    DrawNotificationPicture(Canvas, FIcons[Place].Picture, Icon);
  end;
  DrawTextInBox(Canvas, ControlFace, 'Customize...', CustomizeBounds, AlignTextCenter, Theme.Link);
end;

procedure TNotificationOverflow.Open;
var
  Place: LongInt;
  Box: TRectangle;
begin
  Popup;
  PrepareToReceive;
  Say('notification-overflow ' + IntToStr(Length(FIcons)));
  for Place := 0 to High(FIcons) do
  begin
    Box := CellBounds(Place);
    SayPlace(Format('overflow-%u', [FIcons[Place].Number]), Self, (Box.Left + Box.Right) div 2,
      (Box.Top + Box.Bottom) div 2);
  end;
  Box := CustomizeBounds;
  SayPlace('overflow-customize', Self, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2);
end;

procedure TNotificationOverflow.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Hot: LongInt;
begin
  inherited PointerMove(X, Y, Buttons);
  Hot := PlaceAt(X, Y);
  if Hot = FHot then
    Exit;
  FHot := Hot;
  Invalidate;
end;

procedure TNotificationOverflow.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Place: LongInt;
  Handler: TOverflowIconEvent;
  Customize: TOverflowEvent;
begin
  inherited PointerUp(X, Y, Button);
  if Closing or not ContainsPixel(X, Y) then
    Exit;
  if RectangleContainsPoint(CustomizeBounds, X, Y) and (Button = ButtonLeft) then
  begin
    Customize := FOnCustomize;
    Dismiss;
    if Assigned(Customize) then
      Customize();
    Exit;
  end;
  Place := PlaceAt(X, Y);
  if Place < 0 then
    Exit;
  Handler := FOnIconClicked;
  Dismiss;
  if Assigned(Handler) then
    Handler(FIndexes[Place], Button);
end;

{ Escape closes it, as it closes a menu. }
procedure TNotificationOverflow.KeyDown(Code, Character, Modifiers: LongWord);
begin
  if Code = KeyEscape then
    Dismiss
  else
    inherited KeyDown(Code, Character, Modifiers);
end;

end.
