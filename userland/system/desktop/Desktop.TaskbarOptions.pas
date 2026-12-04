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
  The taskbar's options as values, and the names they are kept by in
  the settings (Desktop.TaskbarSettings reads and writes them; checked
  on the host, tools/ShellTest).

    Locked              the taskbar cannot be moved or resized
    AutoHide            it slides away until the pointer reaches its edge
    SmallIcons          small taskbar buttons: a 30-unit taskbar with 16-unit
                        icons instead of 40 and 32 (Desktop.TaskbarMetrics)
    Edge                the display edge it runs along: bottom, top,
                        left or right
    Rows                how many rows of buttons (1 to MaximumRows)
    Combine             a program's windows on one button: always (and
                        no captions), when-full, or never
    Peek                the pointer resting on a thumbnail or the
                        show-desktop button shows that window or the
                        desktop
    AllDesktops         buttons for the windows of every virtual
                        desktop, not only the one shown
    DesktopSwitcher     the virtual desktops' switcher on the taskbar
    DesktopCount        how many virtual desktops (1 to 16)
    DesktopNames        their names, in order ('' for the default)
    PinnedPrograms      the programs with a button of their own (their
                        executables' names), in order
    ExtraClocks         more clocks in the calendar: zone, a tab, label
}
unit Desktop.TaskbarOptions;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  MaximumRows = 4;
  DefaultDesktopCount = 4;
  { Virtual desktops (Windowing.Protocol's MaximumDesktops). }
  MostDesktops = 16;

type
  TTaskbarEdge = (EdgeBottom, EdgeTop, EdgeLeft, EdgeRight);
  TCombineMode = (CombineAlways, CombineWhenFull, CombineNever);
  { What the user chose for a notification icon: shown on the taskbar,
    hidden behind the chevron, or hidden but its notifications shown. }
  TIconVisibility = (IconShown, IconHidden, IconNotificationsOnly);

  TTaskbarOptions = record
    Locked: Boolean;
    AutoHide: Boolean;
    SmallIcons: Boolean;
    Edge: TTaskbarEdge;
    Rows: LongInt;
    Combine: TCombineMode;
    Peek: Boolean;
    AllDesktops: Boolean;
    DesktopSwitcher: Boolean;
    DesktopCount: LongInt;
    DesktopNames: TStringArray;
    PinnedPrograms: TStringArray;
    ExtraClocks: TStringArray;
  end;

function DefaultTaskbarOptions: TTaskbarOptions;

function EdgeName(Edge: TTaskbarEdge): string;
function EdgeFromName(const Name: string; Default: TTaskbarEdge): TTaskbarEdge;
function CombineName(Mode: TCombineMode): string;
function CombineFromName(const Name: string; Default: TCombineMode): TCombineMode;
function IconVisibilityName(Visibility: TIconVisibility): string;
function IconVisibilityFromName(const Name: string; Default: TIconVisibility): TIconVisibility;

function IsHorizontal(Edge: TTaskbarEdge): Boolean;
{ Desktop Index's name: the user's, else "Desktop N" (counted from 1). }
function DesktopName(const Options: TTaskbarOptions; Index: LongInt): string;
procedure SetDesktopName(var Options: TTaskbarOptions; Index: LongInt; const Name: string);
{ Takes desktop Index's name away (the names after it move up). }
procedure RemoveDesktopName(var Options: TTaskbarOptions; Index: LongInt);

function IndexOfText(const List: TStringArray; const Text: string): LongInt;
{ Text added at the end (or at Place) unless there already. }
procedure AddText(var List: TStringArray; const Text: string; Place: LongInt = -1);
procedure RemoveText(var List: TStringArray; const Text: string);
{ The item at From moved to To (both indexes of List). }
procedure MoveText(var List: TStringArray; From, To_: LongInt);

{ An extra clock's line, and its parts. }
function ClockLine(const Zone, Caption: string): string;
procedure SplitClockLine(const Line: string; out Zone, Caption: string);

implementation

const
  EdgeNames: array[TTaskbarEdge] of string = ('bottom', 'top', 'left', 'right');
  CombineNames: array[TCombineMode] of string = ('always', 'when-full', 'never');
  IconVisibilityNames: array[TIconVisibility] of string = ('show', 'hide', 'notifications');

function DefaultTaskbarOptions: TTaskbarOptions;
begin
  Result.Locked := True;
  Result.AutoHide := False;
  Result.SmallIcons := False;
  Result.Edge := EdgeBottom;
  Result.Rows := 1;
  Result.Combine := CombineWhenFull;
  Result.Peek := True;
  Result.AllDesktops := False;
  Result.DesktopSwitcher := True;
  Result.DesktopCount := DefaultDesktopCount;
  Result.DesktopNames := nil;
  Result.PinnedPrograms := nil;
  Insert('files', Result.PinnedPrograms, 0);
  Insert('browser', Result.PinnedPrograms, 1);
  Insert('terminal', Result.PinnedPrograms, 2);
  Result.ExtraClocks := nil;
end;

function EdgeName(Edge: TTaskbarEdge): string;
begin
  Result := EdgeNames[Edge];
end;

function EdgeFromName(const Name: string; Default: TTaskbarEdge): TTaskbarEdge;
var
  Edge: TTaskbarEdge;
begin
  for Edge := Low(TTaskbarEdge) to High(TTaskbarEdge) do
    if EdgeNames[Edge] = Name then
      Exit(Edge);
  Result := Default;
end;

function CombineName(Mode: TCombineMode): string;
begin
  Result := CombineNames[Mode];
end;

function CombineFromName(const Name: string; Default: TCombineMode): TCombineMode;
var
  Mode: TCombineMode;
begin
  for Mode := Low(TCombineMode) to High(TCombineMode) do
    if CombineNames[Mode] = Name then
      Exit(Mode);
  Result := Default;
end;

function IconVisibilityName(Visibility: TIconVisibility): string;
begin
  Result := IconVisibilityNames[Visibility];
end;

function IconVisibilityFromName(const Name: string; Default: TIconVisibility): TIconVisibility;
var
  Visibility: TIconVisibility;
begin
  for Visibility := Low(TIconVisibility) to High(TIconVisibility) do
    if IconVisibilityNames[Visibility] = Name then
      Exit(Visibility);
  Result := Default;
end;

function IsHorizontal(Edge: TTaskbarEdge): Boolean;
begin
  Result := Edge in [EdgeBottom, EdgeTop];
end;

function DesktopName(const Options: TTaskbarOptions; Index: LongInt): string;
begin
  Result := '';
  if (Index >= 0) and (Index < Length(Options.DesktopNames)) then
    Result := Trim(Options.DesktopNames[Index]);
  if Result = '' then
    Result := 'Desktop ' + IntToStr(Index + 1);
end;

procedure SetDesktopName(var Options: TTaskbarOptions; Index: LongInt; const Name: string);
begin
  if (Index < 0) or (Index >= MostDesktops) then
    Exit;
  while Length(Options.DesktopNames) <= Index do
    Insert('', Options.DesktopNames, Length(Options.DesktopNames));
  Options.DesktopNames[Index] := Trim(Name);
  { No empty names at the end. }
  while (Length(Options.DesktopNames) > 0) and (Options.DesktopNames[High(Options.DesktopNames)] = '') do
    SetLength(Options.DesktopNames, Length(Options.DesktopNames) - 1);
end;

procedure RemoveDesktopName(var Options: TTaskbarOptions; Index: LongInt);
begin
  if (Index >= 0) and (Index < Length(Options.DesktopNames)) then
    Delete(Options.DesktopNames, Index, 1);
end;

function IndexOfText(const List: TStringArray; const Text: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(List) do
    if List[Index] = Text then
      Exit(Index);
  Result := -1;
end;

procedure AddText(var List: TStringArray; const Text: string; Place: LongInt);
begin
  if (Text = '') or (IndexOfText(List, Text) >= 0) then
    Exit;
  if (Place < 0) or (Place > Length(List)) then
    Place := Length(List);
  Insert(Text, List, Place);
end;

procedure RemoveText(var List: TStringArray; const Text: string);
var
  Index: LongInt;
begin
  Index := IndexOfText(List, Text);
  if Index >= 0 then
    Delete(List, Index, 1);
end;

procedure MoveText(var List: TStringArray; From, To_: LongInt);
var
  Text: string;
begin
  if (From < 0) or (From >= Length(List)) or (To_ < 0) or (To_ >= Length(List)) or (From = To_) then
    Exit;
  Text := List[From];
  Delete(List, From, 1);
  Insert(Text, List, To_);
end;

function ClockLine(const Zone, Caption: string): string;
begin
  Result := Zone + #9 + Caption;
end;

procedure SplitClockLine(const Line: string; out Zone, Caption: string);
var
  Tab: LongInt;
begin
  Tab := Pos(#9, Line);
  if Tab = 0 then
  begin
    Zone := Line;
    Caption := Line;
    Exit;
  end;
  Zone := Copy(Line, 1, Tab - 1);
  Caption := Copy(Line, Tab + 1, MaxInt);
  if Caption = '' then
    Caption := Zone;
end;

end.
