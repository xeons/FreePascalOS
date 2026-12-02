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
  The taskbar's band: grouping windows by program with the pinned ones
  (Desktop.TaskGroups) and where the buttons go in each combining mode
  (Desktop.TaskLayout).
}
unit ShellTest.Band;

{$mode objfpc}
{$H+}

interface

procedure CheckGrouping;
procedure CheckLayout;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Desktop.TaskbarOptions,
  Desktop.TaskGroups,
  Desktop.TaskLayout,
  ShellTest.Checks;

function Texts(const Items: array of string): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for Index := 0 to High(Items) do
    Result[Index] := Items[Index];
end;

function Joined(const List: TStringArray): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(List) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + List[Index];
  end;
end;

function Window(Id: LongWord; const ProgramName: string): TGroupedWindow;
begin
  Result.Id := Id;
  Result.ProgramName := ProgramName;
end;

function SomeWindows: TGroupedWindows;
begin
  Result := nil;
  Insert(Window(10, 'notepad'), Result, Length(Result));
  Insert(Window(11, 'calculator'), Result, Length(Result));
  Insert(Window(12, 'notepad'), Result, Length(Result));
  Insert(Window(13, 'files'), Result, Length(Result));
end;

procedure CheckGrouping;
var
  Order: TStringArray;
  Pinned: TStringArray;
  Groups: TTaskGroups;
  Windows: TGroupedWindows;
  Group: LongInt;
  Place: LongInt;
begin
  Check('groups: a window of the desktop shown has a button', WindowOnTaskbar(1, False, 1, False));
  Check('groups: one of another desktop has none', not WindowOnTaskbar(0, False, 1, False));
  Check('groups: unless every desktop''s are shown', WindowOnTaskbar(0, False, 1, True));
  Check('groups: one on every desktop always has one', WindowOnTaskbar(0, True, 1, False));
  Order := nil;
  Pinned := Texts(['files', 'browser']);
  Groups := GroupWindows(Order, Pinned, SomeWindows);
  CheckText('groups: pinned first, then programs as their windows came', Joined(Order),
    'files,browser,notepad,calculator');
  CheckNumber('groups: one group per program', Length(Groups), 4);
  CheckNumber('groups: a program''s windows together', Length(Groups[2].Windows), 2);
  Check('groups: in the order they came', (Groups[2].Windows[0] = 10) and (Groups[2].Windows[1] = 12));
  Check('groups: a pinned program''s windows on its button', (Length(Groups[0].Windows) = 1) and Groups[0].Pinned);
  Check('groups: a pinned program without windows keeps its button', (Length(Groups[1].Windows) = 0) and
    Groups[1].Pinned);
  Check('groups: finding a window', FindWindowInGroups(Groups, 12, Group, Place) and (Group = 2) and (Place = 1));
  { The calculator's window goes: so does its button. }
  Windows := SomeWindows;
  Delete(Windows, 1, 1);
  Groups := GroupWindows(Order, Pinned, Windows);
  CheckText('groups: a program with no window left goes', Joined(Order), 'files,browser,notepad');
  { Dragged: notepad first. }
  MoveText(Order, 2, 0);
  Groups := GroupWindows(Order, Pinned, Windows);
  CheckText('groups: dragged into another order, it is kept', Joined(Order), 'notepad,files,browser');
  CheckText('groups: the pinned ones in the band''s order', Joined(PinnedInBandOrder(Texts(['browser', 'notepad',
    'files']), Pinned)), 'browser,files');
  { Pinning a running program keeps its place; a new pinned one comes
    after the last pinned. }
  Pinned := Texts(['files', 'browser', 'terminal']);
  Groups := GroupWindows(Order, Pinned, Windows);
  CheckText('groups: a newly pinned program comes after the pinned ones', Joined(Order),
    'notepad,files,browser,terminal');
  Order := Texts(['notepad']);
  UpdateBandOrder(Order, Texts(['terminal']), nil);
  CheckText('groups: unpinned and without windows, a program goes', Joined(Order), 'terminal');
end;

function Metrics(Width: LongInt): TBandMetrics;
begin
  Result.Horizontal := True;
  Result.Width := Width;
  Result.Height := 30;
  Result.Rows := 1;
  Result.ButtonThickness := 24;
  Result.IconButtonLength := 40;
  Result.LeastCaptionedLength := 72;
  Result.MostCaptionedLength := 160;
  Result.Gap := 4;
  Result.CaptionsWhenVertical := False;
end;

function CountCaptioned(const Buttons: TBandButtons): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(Buttons) do
    if Buttons[Index].Captioned then
      Inc(Result);
end;

procedure CheckLayout;
var
  Order: TStringArray;
  Groups: TTaskGroups;
  Buttons: TBandButtons;
  Wide: TBandMetrics;
  Rows: TBandMetrics;
  Many: TGroupedWindows;
  Index: LongInt;
begin
  Order := nil;
  Groups := GroupWindows(Order, Texts(['files', 'browser']), SomeWindows);
  Buttons := LayOutBand(Groups, CombineAlways, Metrics(1000));
  CheckNumber('layout: always combined, a button per program', Length(Buttons), 4);
  CheckNumber('layout: always combined, no captions', CountCaptioned(Buttons), 0);
  CheckNumber('layout: square buttons', RectangleWidth(Buttons[0].Bounds), 40);
  Buttons := LayOutBand(Groups, CombineNever, Metrics(1000));
  { files (1 window), browser (pinned, none), notepad (2), calculator (1). }
  CheckNumber('layout: never combined, a button per window and pinned program', Length(Buttons), 5);
  CheckNumber('layout: never combined, captions on windows', CountCaptioned(Buttons), 4);
  CheckNumber('layout: captioned buttons at most their widest', RectangleWidth(Buttons[0].Bounds), 160);
  Check('layout: the pinned program without windows is square', not Buttons[1].Captioned and
    (RectangleWidth(Buttons[1].Bounds) = 40));
  Check('layout: buttons side by side with a gap', Buttons[1].Bounds.Left = Buttons[0].Bounds.Right + 4);
  Buttons := LayOutBand(Groups, CombineWhenFull, Metrics(1000));
  CheckNumber('layout: when full, each window while they fit', Length(Buttons), 5);
  Buttons := LayOutBand(Groups, CombineWhenFull, Metrics(300));
  Check('layout: when full, the program with most windows combined first', GroupCombined(Buttons, 2) and
    not GroupCombined(Buttons, 3));
  CheckNumber('layout: combined when full keeps its caption', CountCaptioned(Buttons), 3);
  Many := nil;
  for Index := 1 to 20 do
    Insert(Window(Index, 'notepad'), Many, Length(Many));
  Order := nil;
  Groups := GroupWindows(Order, nil, Many);
  Buttons := LayOutBand(Groups, CombineNever, Metrics(500));
  Check('layout: too many, the captions shrink but stay squares at least',
    RectangleWidth(Buttons[0].Bounds) >= 40);
  Rows := Metrics(500);
  Rows.Rows := 2;
  Rows.Height := 60;
  Buttons := LayOutBand(Groups, CombineNever, Rows);
  Check('layout: more rows: the buttons flow onto the second', Buttons[High(Buttons)].Bounds.Top >= 30);
  Wide := Metrics(64);
  Wide.Horizontal := False;
  Wide.Height := 600;
  Order := nil;
  Groups := GroupWindows(Order, Texts(['files']), SomeWindows);
  Buttons := LayOutBand(Groups, CombineNever, Wide);
  Check('layout: vertical, stacked as wide as the taskbar', (Buttons[1].Bounds.Top = 28) and
    (RectangleWidth(Buttons[1].Bounds) = 64));
  CheckNumber('layout: vertical and narrow, no captions', CountCaptioned(Buttons), 0);
  Check('layout: the button at a point', ButtonAtPoint(Buttons, 10, 30) = 1);
end;

end.
