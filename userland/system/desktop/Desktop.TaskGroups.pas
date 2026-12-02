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
  The taskbar's buttons as groups, one per program (checked on the
  host, tools/ShellTest).

  The band shows the pinned programs and the programs with windows, in
  the band's order: a list of programs (their executables' names) the
  user may rearrange by dragging. Pinned programs come first to begin
  with, in the order they were pinned; a program that gets a window is
  added at the end and leaves the order when its last window goes,
  unless pinned. A group holds its program's windows in the order they
  appeared; which windows count is decided before (the virtual desktop
  shown, or all of them: WindowOnTaskbar).
}
unit Desktop.TaskGroups;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TGroupedWindow = record
    Id: LongWord;
    { Its program's name. }
    ProgramName: string;
  end;
  TGroupedWindows = array of TGroupedWindow;

  TTaskGroup = record
    ProgramName: string;
    Pinned: Boolean;
    { Its windows' numbers, in the order they appeared. }
    Windows: array of LongWord;
  end;
  TTaskGroups = array of TTaskGroup;

{ Whether a window on Desktop (or on every desktop) has a button while
  Current is shown; AllDesktops: the taskbar shows every desktop's. }
function WindowOnTaskbar(Desktop: LongInt; OnEveryDesktop: Boolean; Current: LongInt; AllDesktops: Boolean): Boolean;
{ Brings Order up to date: programs no longer pinned nor running go,
  pinned ones missing come after the last pinned one there (first, if
  none), running ones missing at the end. }
procedure UpdateBandOrder(var Order: TStringArray; const Pinned: TStringArray; const Windows: TGroupedWindows);
{ The groups in Order's order (Order brought up to date first). }
function GroupWindows(var Order: TStringArray; const Pinned: TStringArray; const Windows: TGroupedWindows): TTaskGroups;
{ The pinned programs in the order Order has them (after a drag). }
function PinnedInBandOrder(const Order, Pinned: TStringArray): TStringArray;
function IndexOfGroup(const Groups: TTaskGroups; const ProgramName: string): LongInt;
{ The group and place of window Id; False if no group has it. }
function FindWindowInGroups(const Groups: TTaskGroups; Id: LongWord; out Group, Place: LongInt): Boolean;

implementation

function WindowOnTaskbar(Desktop: LongInt; OnEveryDesktop: Boolean; Current: LongInt; AllDesktops: Boolean): Boolean;
begin
  Result := AllDesktops or OnEveryDesktop or (Desktop = Current);
end;

function Contains(const List: TStringArray; const Text: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(List) do
    if List[Index] = Text then
      Exit(True);
  Result := False;
end;

function HasWindowOf(const Windows: TGroupedWindows; const ProgramName: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Windows) do
    if Windows[Index].ProgramName = ProgramName then
      Exit(True);
  Result := False;
end;

procedure UpdateBandOrder(var Order: TStringArray; const Pinned: TStringArray; const Windows: TGroupedWindows);
var
  Index: LongInt;
  LastPinned: LongInt;
begin
  for Index := High(Order) downto 0 do
    if not Contains(Pinned, Order[Index]) and not HasWindowOf(Windows, Order[Index]) then
      Delete(Order, Index, 1);
  for Index := 0 to High(Pinned) do
    if (Pinned[Index] <> '') and not Contains(Order, Pinned[Index]) then
    begin
      LastPinned := High(Order);
      while (LastPinned >= 0) and not Contains(Pinned, Order[LastPinned]) do
        Dec(LastPinned);
      Insert(Pinned[Index], Order, LastPinned + 1);
    end;
  for Index := 0 to High(Windows) do
    if (Windows[Index].ProgramName <> '') and not Contains(Order, Windows[Index].ProgramName) then
      Insert(Windows[Index].ProgramName, Order, Length(Order));
end;

function GroupWindows(var Order: TStringArray; const Pinned: TStringArray; const Windows: TGroupedWindows): TTaskGroups;
var
  Index: LongInt;
  Group: LongInt;
begin
  UpdateBandOrder(Order, Pinned, Windows);
  Result := nil;
  SetLength(Result, Length(Order));
  for Index := 0 to High(Order) do
  begin
    Result[Index].ProgramName := Order[Index];
    Result[Index].Pinned := Contains(Pinned, Order[Index]);
    Result[Index].Windows := nil;
  end;
  for Index := 0 to High(Windows) do
  begin
    Group := IndexOfGroup(Result, Windows[Index].ProgramName);
    if Group >= 0 then
      Insert(Windows[Index].Id, Result[Group].Windows, Length(Result[Group].Windows));
  end;
end;

function PinnedInBandOrder(const Order, Pinned: TStringArray): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to High(Order) do
    if Contains(Pinned, Order[Index]) then
      Insert(Order[Index], Result, Length(Result));
  { Pinned programs not in the order (none should be) keep their place
    at the end. }
  for Index := 0 to High(Pinned) do
    if not Contains(Result, Pinned[Index]) then
      Insert(Pinned[Index], Result, Length(Result));
end;

function IndexOfGroup(const Groups: TTaskGroups; const ProgramName: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Groups) do
    if Groups[Index].ProgramName = ProgramName then
      Exit(Index);
  Result := -1;
end;

function FindWindowInGroups(const Groups: TTaskGroups; Id: LongWord; out Group, Place: LongInt): Boolean;
var
  GroupIndex: LongInt;
  WindowIndex: LongInt;
begin
  for GroupIndex := 0 to High(Groups) do
    for WindowIndex := 0 to High(Groups[GroupIndex].Windows) do
      if Groups[GroupIndex].Windows[WindowIndex] = Id then
      begin
        Group := GroupIndex;
        Place := WindowIndex;
        Exit(True);
      end;
  Group := -1;
  Place := -1;
  Result := False;
end;

end.
