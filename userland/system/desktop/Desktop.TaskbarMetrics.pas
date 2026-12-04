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
  The taskbar's dimensions with large and with small buttons, in logical
  units (pixels at the display scale 1, 96 dots per inch; every part
  multiplies them by the scale). Checked on the host, tools/ShellTest.

  They are those of the classic large-icon taskbar of 2009 and its
  small-button setting:

                                  large   small
    a row (the taskbar's height)    40      30
    a vertical taskbar's column     62      46
    a button, from one to the next  62      46   (60 or 44 wide, 2 apart)
    a button's height               38      28   (centred in its row)
    the icon in a button            32      16
    the Start button's room         54      54   (the round mark's width)
    a notification icon             16      16   (in 24 units each)
    the clock                     time   time    (large: the date under it)
                                  date
    the show-desktop strip          15      15
    a captioned button           72-160  72-160  (between least and most)

  Icons are drawn at their exact size from an icon file's entry of that
  size (Controls.IconFiles; the theme's files have 16, 20, 24, 32, 40,
  48, 64 and 96 pixels, so 32 and 16 at every usual scale are real
  entries, never a smaller picture grown).
}
unit Desktop.TaskbarMetrics;

{$mode objfpc}

interface

type
  TTaskbarMetrics = record
    { A row's height along the bottom or the top; a column's width along a side. }
    RowThickness: LongInt;
    ColumnThickness: LongInt;
    { A square (icon) button's width and the room between buttons. }
    ButtonLength: LongInt;
    ButtonGap: LongInt;
    { A button's height (across a horizontal taskbar). }
    ButtonThickness: LongInt;
    IconSize: LongInt;
    { A captioned button's least and most width. }
    LeastCaptionedLength: LongInt;
    MostCaptionedLength: LongInt;
    { The Start button's room along the taskbar, and its mark's size. }
    StartLength: LongInt;
    StartMarkSize: LongInt;
    { A notification icon and the room each takes. }
    NotificationIconSize: LongInt;
    NotificationIconRoom: LongInt;
    { The clock shows the date under the time. }
    ClockShowsDate: Boolean;
    ShowDesktopLength: LongInt;
  end;

{ The dimensions with small buttons (SmallButtons) or large. }
function TaskbarMetricsFor(SmallButtons: Boolean): TTaskbarMetrics;

implementation

function TaskbarMetricsFor(SmallButtons: Boolean): TTaskbarMetrics;
begin
  if SmallButtons then
  begin
    Result.RowThickness := 30;
    Result.ColumnThickness := 46;
    Result.ButtonLength := 44;
    Result.ButtonThickness := 28;
    Result.IconSize := 16;
    Result.StartMarkSize := 18;
    Result.ClockShowsDate := False;
  end
  else
  begin
    Result.RowThickness := 40;
    Result.ColumnThickness := 62;
    Result.ButtonLength := 60;
    Result.ButtonThickness := 38;
    Result.IconSize := 32;
    Result.StartMarkSize := 24;
    Result.ClockShowsDate := True;
  end;
  Result.ButtonGap := 2;
  Result.LeastCaptionedLength := 72;
  Result.MostCaptionedLength := 160;
  Result.StartLength := 54;
  Result.NotificationIconSize := 16;
  Result.NotificationIconRoom := 24;
  Result.ShowDesktopLength := 15;
end;

end.
