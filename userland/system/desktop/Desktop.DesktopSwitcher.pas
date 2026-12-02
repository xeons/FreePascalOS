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
  The virtual desktops' switcher on the taskbar: a small screen for each
  desktop, numbered, the one shown in the selection colour, with a dot
  for each of its windows (up to four), and a plus to add one. A click
  shows that desktop, the wheel the next or the one before, a click on
  the plus adds a desktop and shows it; a right click opens its menu
  (OnMenu: the desktop under the pointer, or -1). Its tooltip is the
  desktop's name. It is laid out along the taskbar, across it on a
  vertical one. In the outlined look the screens are rounded tiles with
  an outline, the shown one filled with the accent, and the plus a flat
  part that lights up under the pointer.

  It says "place desktop-N X Y" (from 1) and "place desktop-add X Y".
}
unit Desktop.DesktopSwitcher;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Desktop.VirtualDesktops;

type
  TDesktopSwitcher = class;
  TDesktopMenuEvent = procedure(Sender: TDesktopSwitcher; Desktop: LongInt; X, Y: LongInt) of object;

  TDesktopSwitcher = class(TControl)
  private
    FDesktops: TVirtualDesktops;
    FWindowCounts: array of LongInt;
    FHorizontal: Boolean;
    FHot: LongInt;
    FOnMenu: TDesktopMenuEvent;
    function BoxCount: LongInt;
    function BoxBounds(Index: LongInt): TRectangle;
    function BoxAt(X, Y: LongInt): LongInt;
    function AddBox: LongInt;
    procedure PaintBoxFace(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle; out TextColor: TColor);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
    procedure Wheel(Steps: LongInt); override;
  public
    constructor CreateSwitcher(AParent: TControl; Desktops: TVirtualDesktops);
    { The windows on each desktop (index: the desktop). }
    procedure SetWindowCounts(const Counts: array of LongInt);
    { The room it wants along the taskbar (logical units) for a taskbar
      Thickness thick. }
    function PreferredLength(Thickness: LongInt): LongInt;
    function HintAt(X, Y: LongInt; out Area: TRectangle): string; override;
    procedure TellPlaces;
    property Horizontal: Boolean read FHorizontal write FHorizontal;
    property OnMenu: TDesktopMenuEvent read FOnMenu write FOnMenu;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Controls.Text,
  Controls.OutlinedParts,
  Desktop.Report;

const
  { Logical units: a desktop's little screen across, and between them. }
  BoxWidth = 28;
  BoxGap = 3;

constructor TDesktopSwitcher.CreateSwitcher(AParent: TControl; Desktops: TVirtualDesktops);
begin
  inherited Create(AParent);
  FDesktops := Desktops;
  FHorizontal := True;
  FHot := -1;
  ShowHint := True;
end;

procedure TDesktopSwitcher.SetWindowCounts(const Counts: array of LongInt);
var
  Index: LongInt;
begin
  SetLength(FWindowCounts, Length(Counts));
  for Index := 0 to High(Counts) do
    FWindowCounts[Index] := Counts[Index];
  Invalidate;
end;

{ The desktops' boxes and the plus. }
function TDesktopSwitcher.BoxCount: LongInt;
begin
  Result := FDesktops.Count + 1;
end;

function TDesktopSwitcher.AddBox: LongInt;
begin
  Result := FDesktops.Count;
end;

function TDesktopSwitcher.PreferredLength(Thickness: LongInt): LongInt;
begin
  if FHorizontal then
    Result := BoxCount * (BoxWidth + BoxGap) + BoxGap
  else
    Result := BoxCount * (Thickness * 2 div 5 + BoxGap) + BoxGap;
end;

function TDesktopSwitcher.BoxBounds(Index: LongInt): TRectangle;
var
  Width: LongInt;
  Height: LongInt;
  Step: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  Height := RectangleHeight(PixelBounds);
  if FHorizontal then
  begin
    Step := Scaled(BoxWidth + BoxGap);
    Result := MakeRectangle(Scaled(BoxGap) + Index * Step, Scaled(2), Scaled(BoxWidth), Height - Scaled(4));
  end
  else
  begin
    Step := (Width * 2 div 5) + Scaled(BoxGap);
    Result := MakeRectangle(Scaled(4), Scaled(BoxGap) + Index * Step, Width - Scaled(8), Width * 2 div 5);
  end;
end;

function TDesktopSwitcher.BoxAt(X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to BoxCount - 1 do
    if RectangleContainsPoint(BoxBounds(Index), X, Y) then
      Exit(Index);
  Result := -1;
end;

{ A desktop's screen (or the plus) without its number and dots; the
  colour they are drawn in comes back in TextColor. }
procedure TDesktopSwitcher.PaintBoxFace(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle;
  out TextColor: TColor);
var
  Face: TColor;
  Edge: TColor;
begin
  if Theme.OutlinedLook then
  begin
    if Index = AddBox then
    begin
      if Index = FHot then
        DrawOutlinedFlatPart(Canvas, Box, PartStateHot, False);
      TextColor := Theme.TaskbarText;
    end
    else if Index = FDesktops.Current then
    begin
      if Index = FHot then
        Face := Theme.AccentHot
      else
        Face := Theme.Accent;
      DrawOutlinedBox(Canvas, Box, ControlRadius, Face, Theme.AccentPressed);
      TextColor := Theme.AccentText;
    end
    else
    begin
      Face := Theme.Field;
      Edge := Theme.Outline;
      if Index = FHot then
      begin
        Face := Theme.AccentSoft;
        Edge := Theme.Accent;
      end;
      DrawOutlinedBox(Canvas, Box, ControlRadius, Face, Edge);
      TextColor := Theme.FieldText;
    end;
    Exit;
  end;
  if Index = AddBox then
  begin
    if Index = FHot then
      FillRectangle(Canvas, Box, MixColors(Theme.TaskbarFace, Theme.Highlight, 96));
    TextColor := Theme.TaskbarText;
    Exit;
  end;
  if Index = FDesktops.Current then
  begin
    Face := Theme.Selection;
    TextColor := Theme.SelectionText;
  end
  else
  begin
    Face := Theme.Field;
    if Index = FHot then
      Face := MixColors(Theme.Field, Theme.Selection, 48);
    TextColor := Theme.FieldText;
  end;
  FillRectangle(Canvas, Box, Face);
  DrawBevel(Canvas, Box, SunkenThemeBevel);
end;

procedure TDesktopSwitcher.Paint(var Canvas: TCanvas);
var
  Index: LongInt;
  Box: TRectangle;
  TextColor: TColor;
  Dot: LongInt;
  Dots: LongInt;
  Side: LongInt;
  Middle: LongInt;
  DotBox: TRectangle;
begin
  Side := Scaled(3);
  if Side < 2 then
    Side := 2;
  for Index := 0 to BoxCount - 1 do
  begin
    Box := BoxBounds(Index);
    PaintBoxFace(Canvas, Index, Box, TextColor);
    if Index = AddBox then
    begin
      DrawTextInBox(Canvas, ControlBoldFace, '+', Box, AlignTextCenter, TextColor);
      Continue;
    end;
    DrawTextInBox(Canvas, ControlFace, IntToStr(Index + 1), MakeRectangle(Box.Left, Box.Top, RectangleWidth(Box),
      RectangleHeight(Box) - Side - Scaled(1)), AlignTextCenter, TextColor);
    { A dot for each window, up to four. }
    Dots := 0;
    if Index < Length(FWindowCounts) then
      Dots := FWindowCounts[Index];
    if Dots > 4 then
      Dots := 4;
    Middle := (Box.Left + Box.Right) div 2 - (Dots * (Side + Scaled(1))) div 2;
    for Dot := 0 to Dots - 1 do
    begin
      DotBox := MakeRectangle(Middle + Dot * (Side + Scaled(1)), Box.Bottom - Side - Scaled(2), Side, Side);
      if Theme.OutlinedLook then
        FillRoundedBox(Canvas, DotBox, Side div 2, TextColor)
      else
        FillRectangle(Canvas, DotBox, TextColor);
    end;
  end;
end;

procedure TDesktopSwitcher.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Hot: LongInt;
begin
  Hot := BoxAt(X, Y);
  if Hot = FHot then
    Exit;
  FHot := Hot;
  Invalidate;
end;

procedure TDesktopSwitcher.PointerLeave;
begin
  FHot := -1;
  Invalidate;
end;

procedure TDesktopSwitcher.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
begin
  Index := BoxAt(X, Y);
  if Button = ButtonRight then
  begin
    if Index = AddBox then
      Index := -1;
    if Assigned(FOnMenu) then
      FOnMenu(Self, Index, X, Y);
    Exit;
  end;
  if (Button <> ButtonLeft) or (Index < 0) then
    Exit;
  if Index = AddBox then
    FDesktops.Add(True)
  else
  begin
    Say('desktop-switch ' + IntToStr(Index + 1));
    FDesktops.Switch(Index);
  end;
end;

procedure TDesktopSwitcher.Wheel(Steps: LongInt);
begin
  if Steps > 0 then
    FDesktops.SwitchBy(-1)
  else if Steps < 0 then
    FDesktops.SwitchBy(1);
end;

function TDesktopSwitcher.HintAt(X, Y: LongInt; out Area: TRectangle): string;
var
  Index: LongInt;
begin
  Index := BoxAt(X, Y);
  Area := MakeRectangle(0, 0, 0, 0);
  Result := '';
  if Index < 0 then
    Exit;
  Area := BoxBounds(Index);
  if Index = AddBox then
    Result := 'New desktop'
  else
    Result := FDesktops.Name(Index);
end;

procedure TDesktopSwitcher.TellPlaces;
var
  Index: LongInt;
  Box: TRectangle;
  Window: TWindow;
begin
  if Host = nil then
    Exit;
  Window := TWindow(Host.OwnerWindow);
  for Index := 0 to BoxCount - 1 do
  begin
    Box := OffsetRectangle(BoxBounds(Index), PixelBounds.Left, PixelBounds.Top);
    if Index = AddBox then
      SayPlace('desktop-add', Window, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2)
    else
      SayPlace('desktop-' + IntToStr(Index + 1), Window, (Box.Left + Box.Right) div 2, (Box.Top + Box.Bottom) div 2);
  end;
end;

end.
