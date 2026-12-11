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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The lists behind a program's menu on the taskbar (Configuration.ProgramMenus),
  as plain values: kept in the settings as lists of text, worked on
  here without them (so they are checked on the host, tools/ShellTest).

  An item is a document or place the program opened (a path or an
  address, and the title shown); a task is something the program offers
  to do (a title, the arguments to start it with, an icon). Each is
  kept as one line of fields separated by tabs. The recent items are
  the latest first, each once; the frequent ones are counted as they
  are opened and listed most opened first.
}
unit Configuration.ProgramMenuLists;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TProgramMenuItem = record
    { What is opened: a path or an address. }
    Target: string;
    { What the menu shows (the file's name when empty). }
    Title: string;
    { How often it was opened (the frequent list). }
    Count: LongInt;
  end;
  TProgramMenuItems = array of TProgramMenuItem;

  TProgramTask = record
    Title: string;
    { The one argument the program is started with ('' for none). }
    Arguments: string;
    { A name of the icon theme, '' for none. }
    IconName: string;
  end;
  TProgramTasks = array of TProgramTask;

  { An item of the list of everything opened lately, whatever opened it
    (the Start menu's Recent Items): the item and its program. }
  TRecentDocument = record
    ProgramName: string;
    Item: TProgramMenuItem;
  end;
  TRecentDocuments = array of TRecentDocument;

function ProgramMenuItem(const Target, Title: string): TProgramMenuItem;
function ProgramTask(const Title, Arguments, IconName: string): TProgramTask;

{ One item as a settings line, and back (False for a line that is not one). }
function EncodeMenuItem(const Item: TProgramMenuItem): string;
function DecodeMenuItem(const Line: string; out Item: TProgramMenuItem): Boolean;
function EncodeMenuItems(const Items: TProgramMenuItems): TStringArray;
function DecodeMenuItems(const Lines: TStringArray): TProgramMenuItems;
function EncodeTasks(const Tasks: TProgramTasks): TStringArray;
function DecodeTasks(const Lines: TStringArray): TProgramTasks;

{ A recent document as a line (its program, a tab, the item's line),
  and back. }
function EncodeRecentDocuments(const Documents: TRecentDocuments): TStringArray;
function DecodeRecentDocuments(const Lines: TStringArray): TRecentDocuments;
{ Target opened by ProgramName put first among Documents (taken from
  where it was), at most Most kept. }
procedure PutDocumentFirst(var Documents: TRecentDocuments; const ProgramName: string; const Item: TProgramMenuItem;
  Most: LongInt);
procedure RemoveDocument(var Documents: TRecentDocuments; const Target: string);
function IndexOfTarget(const Items: TProgramMenuItems; const Target: string): LongInt;
{ Item put first (taken from where it was), at most Most kept. }
procedure PutFirst(var Items: TProgramMenuItems; const Item: TProgramMenuItem; Most: LongInt);
{ Item counted once more (added with 1), the list sorted most opened
  first (equal counts: the newest first), at most Most kept. }
procedure CountOpened(var Items: TProgramMenuItems; const Item: TProgramMenuItem; Most: LongInt);
{ Item added at the end unless there already. }
procedure AddOnce(var Items: TProgramMenuItems; const Item: TProgramMenuItem);
procedure RemoveTarget(var Items: TProgramMenuItems; const Target: string);
{ Items less those whose targets are in Excluded. }
function WithoutTargets(const Items, Excluded: TProgramMenuItems): TProgramMenuItems;
{ The title an item is shown with: its own, else the last part of its
  target. }
function ShownTitle(const Item: TProgramMenuItem): string;

implementation

const
  Separator = #9;

function ProgramMenuItem(const Target, Title: string): TProgramMenuItem;
begin
  Result.Target := Target;
  Result.Title := Title;
  Result.Count := 0;
end;

function ProgramTask(const Title, Arguments, IconName: string): TProgramTask;
begin
  Result.Title := Title;
  Result.Arguments := Arguments;
  Result.IconName := IconName;
end;

{ Text with no tabs or line ends, so it fits in a field. }
function Field(const Text: string): string;
var
  Index: LongInt;
begin
  Result := Text;
  for Index := 1 to Length(Result) do
    if Result[Index] in [#9, #10, #13] then
      Result[Index] := ' ';
end;

{ The fields of Line, split at the tabs. }
function Fields(const Line: string): TStringArray;
var
  Start: LongInt;
  Index: LongInt;
begin
  Result := nil;
  Start := 1;
  for Index := 1 to Length(Line) + 1 do
    if (Index > Length(Line)) or (Line[Index] = Separator) then
    begin
      Insert(Copy(Line, Start, Index - Start), Result, Length(Result));
      Start := Index + 1;
    end;
end;

function EncodeMenuItem(const Item: TProgramMenuItem): string;
begin
  Result := Field(Item.Target) + Separator + Field(Item.Title) + Separator + IntToStr(Item.Count);
end;

function DecodeMenuItem(const Line: string; out Item: TProgramMenuItem): Boolean;
var
  Parts: TStringArray;
begin
  Parts := Fields(Line);
  Item := ProgramMenuItem('', '');
  Result := (Length(Parts) >= 1) and (Parts[0] <> '');
  if not Result then
    Exit;
  Item.Target := Parts[0];
  if Length(Parts) >= 2 then
    Item.Title := Parts[1];
  if Length(Parts) >= 3 then
    Item.Count := StrToIntDef(Parts[2], 0);
end;

function EncodeMenuItems(const Items: TProgramMenuItems): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for Index := 0 to High(Items) do
    Result[Index] := EncodeMenuItem(Items[Index]);
end;

function DecodeMenuItems(const Lines: TStringArray): TProgramMenuItems;
var
  Index: LongInt;
  Item: TProgramMenuItem;
begin
  Result := nil;
  for Index := 0 to High(Lines) do
    if DecodeMenuItem(Lines[Index], Item) then
      Insert(Item, Result, Length(Result));
end;

function EncodeTasks(const Tasks: TProgramTasks): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Tasks));
  for Index := 0 to High(Tasks) do
    Result[Index] := Field(Tasks[Index].Title) + Separator + Field(Tasks[Index].Arguments) + Separator +
      Field(Tasks[Index].IconName);
end;

function DecodeTasks(const Lines: TStringArray): TProgramTasks;
var
  Index: LongInt;
  Parts: TStringArray;
  Task: TProgramTask;
begin
  Result := nil;
  for Index := 0 to High(Lines) do
  begin
    Parts := Fields(Lines[Index]);
    if (Length(Parts) = 0) or (Parts[0] = '') then
      Continue;
    Task := ProgramTask(Parts[0], '', '');
    if Length(Parts) >= 2 then
      Task.Arguments := Parts[1];
    if Length(Parts) >= 3 then
      Task.IconName := Parts[2];
    Insert(Task, Result, Length(Result));
  end;
end;

function EncodeRecentDocuments(const Documents: TRecentDocuments): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Documents));
  for Index := 0 to High(Documents) do
    Result[Index] := Field(Documents[Index].ProgramName) + Separator + EncodeMenuItem(Documents[Index].Item);
end;

function DecodeRecentDocuments(const Lines: TStringArray): TRecentDocuments;
var
  Index: LongInt;
  Split: LongInt;
  Document: TRecentDocument;
begin
  Result := nil;
  for Index := 0 to High(Lines) do
  begin
    Split := Pos(Separator, Lines[Index]);
    if Split <= 1 then
      Continue;
    Document.ProgramName := Copy(Lines[Index], 1, Split - 1);
    if DecodeMenuItem(Copy(Lines[Index], Split + 1, MaxInt), Document.Item) then
      Insert(Document, Result, Length(Result));
  end;
end;

procedure RemoveDocument(var Documents: TRecentDocuments; const Target: string);
var
  Index: LongInt;
begin
  for Index := High(Documents) downto 0 do
    if Documents[Index].Item.Target = Target then
      Delete(Documents, Index, 1);
end;

procedure PutDocumentFirst(var Documents: TRecentDocuments; const ProgramName: string; const Item: TProgramMenuItem;
  Most: LongInt);
var
  Document: TRecentDocument;
begin
  RemoveDocument(Documents, Item.Target);
  Document.ProgramName := ProgramName;
  Document.Item := Item;
  Insert(Document, Documents, 0);
  if Length(Documents) > Most then
    SetLength(Documents, Most);
end;

function IndexOfTarget(const Items: TProgramMenuItems; const Target: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Items) do
    if Items[Index].Target = Target then
      Exit(Index);
  Result := -1;
end;

procedure PutFirst(var Items: TProgramMenuItems; const Item: TProgramMenuItem; Most: LongInt);
var
  Index: LongInt;
begin
  Index := IndexOfTarget(Items, Item.Target);
  if Index >= 0 then
    Delete(Items, Index, 1);
  Insert(Item, Items, 0);
  if Length(Items) > Most then
    SetLength(Items, Most);
end;

procedure CountOpened(var Items: TProgramMenuItems; const Item: TProgramMenuItem; Most: LongInt);
var
  Index: LongInt;
  Counted: TProgramMenuItem;
begin
  Counted := Item;
  Counted.Count := 1;
  Index := IndexOfTarget(Items, Item.Target);
  if Index >= 0 then
  begin
    Counted.Count := Items[Index].Count + 1;
    if Counted.Title = '' then
      Counted.Title := Items[Index].Title;
    Delete(Items, Index, 1);
  end;
  { Before the first with no more opens than it: the newest first among
    equals. }
  Index := 0;
  while (Index < Length(Items)) and (Items[Index].Count > Counted.Count) do
    Inc(Index);
  Insert(Counted, Items, Index);
  if Length(Items) > Most then
    SetLength(Items, Most);
end;

procedure AddOnce(var Items: TProgramMenuItems; const Item: TProgramMenuItem);
begin
  if IndexOfTarget(Items, Item.Target) < 0 then
    Insert(Item, Items, Length(Items));
end;

procedure RemoveTarget(var Items: TProgramMenuItems; const Target: string);
var
  Index: LongInt;
begin
  Index := IndexOfTarget(Items, Target);
  if Index >= 0 then
    Delete(Items, Index, 1);
end;

function WithoutTargets(const Items, Excluded: TProgramMenuItems): TProgramMenuItems;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to High(Items) do
    if IndexOfTarget(Excluded, Items[Index].Target) < 0 then
      Insert(Items[Index], Result, Length(Result));
end;

function ShownTitle(const Item: TProgramMenuItem): string;
var
  Target: string;
  Index: LongInt;
begin
  if Item.Title <> '' then
    Exit(Item.Title);
  Target := Item.Target;
  while (Length(Target) > 1) and (Target[Length(Target)] = '/') do
    SetLength(Target, Length(Target) - 1);
  Index := Length(Target);
  while (Index > 0) and (Target[Index] <> '/') do
    Dec(Index);
  Result := Copy(Target, Index + 1, MaxInt);
  if Result = '' then
    Result := Target;
end;

end.
