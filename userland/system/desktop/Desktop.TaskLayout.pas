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
  Where the taskbar's buttons go (checked on the host, tools/ShellTest).

  Each group (Desktop.TaskGroups) gets one button, or one per window:
    - a pinned program with no window: a square button with its icon;
    - combined (always): one square button per program, no caption;
    - never combined: a button with a caption per window;
    - combined when full: a captioned button per window while they fit
      at their least width, else the programs with the most windows are
      combined (one captioned button each) until they do.
  Captioned buttons share the room left, each between the least and the
  most width; along a horizontal taskbar they flow from row to row,
  along a vertical one they are stacked, as wide as the taskbar, with
  captions only if it is wide enough. Everything is in pixels, from the
  band's top left.
}
unit Desktop.TaskLayout;

{$mode objfpc}

interface

uses
  Drawing.Rectangles,
  Desktop.TaskbarOptions,
  Desktop.TaskGroups;

type
  TBandMetrics = record
    Horizontal: Boolean;
    { The band's size. }
    Width: LongInt;
    Height: LongInt;
    { Horizontal: how many rows the height holds. }
    Rows: LongInt;
    { A button's size across the band (its height when horizontal). }
    ButtonThickness: LongInt;
    { A square button's length; a captioned one's least and most. }
    IconButtonLength: LongInt;
    LeastCaptionedLength: LongInt;
    MostCaptionedLength: LongInt;
    Gap: LongInt;
    { Vertical: whether the band is wide enough for captions. }
    CaptionsWhenVertical: Boolean;
  end;

  TBandButton = record
    Group: LongInt;
    { The window's place in the group, or -1: the whole group. }
    Window: LongInt;
    Bounds: TRectangle;
    Captioned: Boolean;
  end;
  TBandButtons = array of TBandButton;

function LayOutBand(const Groups: TTaskGroups; Mode: TCombineMode; const Metrics: TBandMetrics): TBandButtons;
{ Whether group Group is shown as one button (combined) in Buttons. }
function GroupCombined(const Buttons: TBandButtons; Group: LongInt): Boolean;
{ The button holding pixel (X, Y), or -1. }
function ButtonAtPoint(const Buttons: TBandButtons; X, Y: LongInt): LongInt;

implementation

type
  TCombined = array of Boolean;

{ The buttons groups make (square ones and captioned ones), combined as
  Combined says. }
procedure CountButtons(const Groups: TTaskGroups; const Combined: TCombined; Mode: TCombineMode;
  out Squares, Captioned: LongInt);
var
  Index: LongInt;
begin
  Squares := 0;
  Captioned := 0;
  for Index := 0 to High(Groups) do
    if Length(Groups[Index].Windows) = 0 then
      Inc(Squares)
    else if Combined[Index] then
    begin
      if Mode = CombineAlways then
        Inc(Squares)
      else
        Inc(Captioned);
    end
    else
      Inc(Captioned, Length(Groups[Index].Windows));
end;

{ How much room the band has along it, all rows together. }
function Room(const Metrics: TBandMetrics): LongInt;
var
  Rows: LongInt;
begin
  if Metrics.Horizontal then
  begin
    Rows := Metrics.Rows;
    if Rows < 1 then
      Rows := 1;
    Result := Rows * Metrics.Width;
  end
  else
    Result := Metrics.Height;
end;

function Fits(Squares, Captioned: LongInt; const Metrics: TBandMetrics): Boolean;
var
  Needed: Int64;
begin
  if Metrics.Horizontal then
    Needed := Int64(Squares) * (Metrics.IconButtonLength + Metrics.Gap) +
      Int64(Captioned) * (Metrics.LeastCaptionedLength + Metrics.Gap)
  else
    Needed := Int64(Squares + Captioned) * (Metrics.ButtonThickness + Metrics.Gap);
  Result := Needed <= Room(Metrics);
end;

{ Which groups get one button. }
function ChooseCombined(const Groups: TTaskGroups; Mode: TCombineMode; const Metrics: TBandMetrics): TCombined;
var
  Index: LongInt;
  Most: LongInt;
  Squares: LongInt;
  Captioned: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Groups));
  for Index := 0 to High(Groups) do
    Result[Index] := Mode = CombineAlways;
  if Mode <> CombineWhenFull then
    Exit;
  repeat
    CountButtons(Groups, Result, Mode, Squares, Captioned);
    if Fits(Squares, Captioned, Metrics) then
      Exit;
    { The group with the most windows not yet combined. }
    Most := -1;
    for Index := 0 to High(Groups) do
      if not Result[Index] and (Length(Groups[Index].Windows) > 1) and
         ((Most < 0) or (Length(Groups[Index].Windows) > Length(Groups[Most].Windows))) then
        Most := Index;
    if Most < 0 then
      Exit;
    Result[Most] := True;
  until False;
end;

{ A captioned button's length: the room left shared, within the least
  and the most (less than the least when nothing else fits, never less
  than a square's). }
function CaptionedLength(Squares, Captioned: LongInt; const Metrics: TBandMetrics): LongInt;
var
  Left: Int64;
begin
  if Captioned = 0 then
    Exit(Metrics.MostCaptionedLength);
  Left := Room(Metrics) - Int64(Squares) * (Metrics.IconButtonLength + Metrics.Gap);
  Result := Left div Captioned - Metrics.Gap;
  if Result > Metrics.MostCaptionedLength then
    Result := Metrics.MostCaptionedLength;
  if Result < Metrics.IconButtonLength then
    Result := Metrics.IconButtonLength;
end;

procedure AddButton(var Buttons: TBandButtons; Group, Window: LongInt; Captioned: Boolean);
var
  Button: TBandButton;
begin
  Button.Group := Group;
  Button.Window := Window;
  Button.Captioned := Captioned;
  Button.Bounds := MakeRectangle(0, 0, 0, 0);
  Insert(Button, Buttons, Length(Buttons));
end;

{ Gives each button its place: along the rows (horizontal), or stacked. }
procedure PlaceButtons(var Buttons: TBandButtons; CaptionLength: LongInt; const Metrics: TBandMetrics);
var
  Index: LongInt;
  Length_: LongInt;
  X: LongInt;
  Row: LongInt;
  RowTop: LongInt;
  RowHeight: LongInt;
  Y: LongInt;
begin
  if Metrics.Horizontal then
  begin
    RowHeight := Metrics.Height;
    if Metrics.Rows > 1 then
      RowHeight := Metrics.Height div Metrics.Rows;
    X := 0;
    Row := 0;
    for Index := 0 to High(Buttons) do
    begin
      if Buttons[Index].Captioned then
        Length_ := CaptionLength
      else
        Length_ := Metrics.IconButtonLength;
      if (X > 0) and (X + Length_ > Metrics.Width) and (Row + 1 < Metrics.Rows) then
      begin
        Inc(Row);
        X := 0;
      end;
      RowTop := Row * RowHeight + (RowHeight - Metrics.ButtonThickness) div 2;
      Buttons[Index].Bounds := MakeRectangle(X, RowTop, Length_, Metrics.ButtonThickness);
      Inc(X, Length_ + Metrics.Gap);
    end;
    Exit;
  end;
  Y := 0;
  for Index := 0 to High(Buttons) do
  begin
    Buttons[Index].Bounds := MakeRectangle(0, Y, Metrics.Width, Metrics.ButtonThickness);
    Inc(Y, Metrics.ButtonThickness + Metrics.Gap);
  end;
end;

function LayOutBand(const Groups: TTaskGroups; Mode: TCombineMode; const Metrics: TBandMetrics): TBandButtons;
var
  Combined: TCombined;
  Index: LongInt;
  Place: LongInt;
  Squares: LongInt;
  Captioned: LongInt;
  CaptionsShown: Boolean;
begin
  Result := nil;
  Combined := ChooseCombined(Groups, Mode, Metrics);
  CaptionsShown := Metrics.Horizontal or Metrics.CaptionsWhenVertical;
  for Index := 0 to High(Groups) do
    if Length(Groups[Index].Windows) = 0 then
      AddButton(Result, Index, -1, False)
    else if Combined[Index] then
      AddButton(Result, Index, -1, CaptionsShown and (Mode <> CombineAlways))
    else
      for Place := 0 to High(Groups[Index].Windows) do
        AddButton(Result, Index, Place, CaptionsShown);
  CountButtons(Groups, Combined, Mode, Squares, Captioned);
  PlaceButtons(Result, CaptionedLength(Squares, Captioned, Metrics), Metrics);
end;

function GroupCombined(const Buttons: TBandButtons; Group: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Buttons) do
    if Buttons[Index].Group = Group then
      Exit(Buttons[Index].Window < 0);
  Result := False;
end;

function ButtonAtPoint(const Buttons: TBandButtons; X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Buttons) do
    if RectangleContainsPoint(Buttons[Index].Bounds, X, Y) then
      Exit(Index);
  Result := -1;
end;

end.
