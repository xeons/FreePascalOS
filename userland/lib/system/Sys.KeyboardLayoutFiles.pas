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
  The keyboard layouts on the system volume: one file each,
  /lib/keyboard/layouts/NAME.layout (Sys.KeyboardLayoutFormat), listed
  by name and description, read and resolved into the kernel's tables
  (Sys.KeyboardLayoutTables), and loaded into the kernel's slots
  (CallLoadKeyboardLayout, root only).
}
unit Sys.KeyboardLayoutFiles;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

const
  KeyboardLayoutFolder = '/lib/keyboard/layouts';
  KeyboardLayoutFileSuffix = '.layout';

type
  TKeyboardLayoutListing = record
    Name: string;
    Description: string;
  end;
  TKeyboardLayoutListings = array of TKeyboardLayoutListing;

{ Every layout file's name and description, by name. }
function ListKeyboardLayoutFiles: TKeyboardLayoutListings;
{ True if NAME.layout is there. }
function KeyboardLayoutFileExists(const Name: string): Boolean;
{ The description a layout file gives, '' if there is no such layout. }
function KeyboardLayoutDescriptionOf(const Name: string): string;
{ Reads and resolves the layout Name. False with Problem when it cannot;
  True with Problem set for something left out. }
function ReadKeyboardLayoutTable(const Name: string; out Table: TAbiKeyboardLayoutTable;
  out Problem: string): Boolean;
{ Reads a layout file elsewhere (one being written): Name is the layout
  it names, Description its description; the layouts it is based on are
  looked for beside it, then in KeyboardLayoutFolder. False with Problem
  when it cannot be read or resolved; True with Problem set for
  something left out. }
function CheckKeyboardLayoutFile(const Path: string; out Name, Description, Problem: string): Boolean;
{ The text of the layout Name's file (False if there is none). }
function ReadKeyboardLayoutText(const Name: string; out Text: string): Boolean;
{ Loads Table into the kernel's slot Slot (root only); an error code. }
function LoadKeyboardLayoutSlot(Slot: LongWord; const Table: TAbiKeyboardLayoutTable): LongInt;
{ Empties slot Slot. }
function EmptyKeyboardLayoutSlot(Slot: LongWord): LongInt;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Files,
  Sys.Errors,
  Sys.KeyboardLayoutFormat,
  Sys.KeyboardLayoutTables;

const
  ReadChunkBytes = 4096;
  { Only so much of a file is read for its description. }
  HeaderLineCount = 40;

function ReadWholeFile(const Path: string; out Text: string): Boolean;
var
  Handle: Int64;
  Chunk: array[0..ReadChunkBytes - 1] of Char;
  Count: Int64;
  Used: SizeInt;
begin
  Text := '';
  Handle := OpenFile(PChar(Path), OpenRead);
  if Handle < 0 then
    Exit(False);
  Used := 0;
  repeat
    Count := ReadFile(Handle, @Chunk[0], SizeOf(Chunk));
    if Count > 0 then
    begin
      if Used + Count > Length(Text) then
        SetLength(Text, (Used + Count) * 2);
      Move(Chunk[0], Text[Used + 1], Count);
      Inc(Used, Count);
    end;
  until Count <= 0;
  CloseFile(Handle);
  SetLength(Text, Used);
  Result := Count = 0;
end;

function LayoutPath(const Name: string): string;
begin
  Result := KeyboardLayoutFolder + '/' + Name + KeyboardLayoutFileSuffix;
end;

function ReadKeyboardLayoutText(const Name: string; out Text: string): Boolean;
begin
  Result := IsLayoutName(Name) and ReadWholeFile(LayoutPath(Name), Text);
end;

var
  { The file CheckKeyboardLayoutFile reads: its layout's name, its text
    and its folder. }
  CheckedName: string;
  CheckedText: string;
  CheckedFolder: string;

{ The layouts of a file being checked: its own text, then its folder's
  files, then the system's. }
function CheckedFileSource(const Wanted: string; out Found: string): Boolean;
begin
  if Wanted = CheckedName then
  begin
    Found := CheckedText;
    Exit(True);
  end;
  Result := IsLayoutName(Wanted) and (ReadWholeFile(CheckedFolder + Wanted + KeyboardLayoutFileSuffix, Found) or
    ReadKeyboardLayoutText(Wanted, Found));
end;

function CheckKeyboardLayoutFile(const Path: string; out Name, Description, Problem: string): Boolean;
var
  Definition: TKeyboardLayoutDefinition;
  Table: TAbiKeyboardLayoutTable;
  Text: string;
begin
  Name := '';
  Description := '';
  if not ReadWholeFile(Path, Text) then
  begin
    Problem := 'cannot be read';
    Exit(False);
  end;
  if not ParseKeyboardLayout(Text, Definition, Problem) then
    Exit(False);
  Name := Definition.Name;
  Description := Definition.Description;
  CheckedName := Name;
  CheckedText := Text;
  CheckedFolder := ExtractFilePath(Path);
  Result := ResolveKeyboardLayout(Name, @CheckedFileSource, Table, Problem);
  CheckedText := '';
end;

function KeyboardLayoutFileExists(const Name: string): Boolean;
begin
  Result := IsLayoutName(Name) and PathExists(PChar(LayoutPath(Name)));
end;

{ The description line of a layout's text, '' if none. }
function DescriptionInText(const Text: string): string;
var
  Lines: TStringArray;
  Index: Integer;
  Line: string;
begin
  Result := '';
  Lines := Text.Split([#10]);
  for Index := 0 to High(Lines) do
  begin
    if Index >= HeaderLineCount then
      Break;
    Line := Trim(Lines[Index]);
    if LowerCase(Copy(Line, 1, 12)) = 'description ' then
      Exit(Trim(Copy(Line, 13, Length(Line))));
  end;
end;

function KeyboardLayoutDescriptionOf(const Name: string): string;
var
  Text: string;
begin
  Result := '';
  if ReadKeyboardLayoutText(Name, Text) then
  begin
    Result := DescriptionInText(Text);
    if Result = '' then
      Result := Name;
  end;
end;

function ListKeyboardLayoutFiles: TKeyboardLayoutListings;
var
  Handle: Int64;
  Entry: TDirectoryEntry;
  FileName: string;
  Listing: TKeyboardLayoutListing;
  Count: Integer;
  Index: Integer;
  Swap: TKeyboardLayoutListing;
begin
  Result := nil;
  Count := 0;
  Handle := OpenFile(KeyboardLayoutFolder, OpenRead);
  if Handle < 0 then
    Exit;
  while ReadDirectoryEntry(Handle, Entry) do
  begin
    FileName := PChar(@Entry.Name[0]);
    if (Length(FileName) <= Length(KeyboardLayoutFileSuffix)) or
       (Copy(FileName, Length(FileName) - Length(KeyboardLayoutFileSuffix) + 1, Length(FileName)) <>
        KeyboardLayoutFileSuffix) then
      Continue;
    Listing.Name := Copy(FileName, 1, Length(FileName) - Length(KeyboardLayoutFileSuffix));
    if not IsLayoutName(Listing.Name) then
      Continue;
    Listing.Description := KeyboardLayoutDescriptionOf(Listing.Name);
    if Count = Length(Result) then
      SetLength(Result, Count * 2 + 16);
    Result[Count] := Listing;
    { Kept in order of name as they come. }
    Index := Count;
    while (Index > 0) and (Result[Index - 1].Name > Result[Index].Name) do
    begin
      Swap := Result[Index - 1];
      Result[Index - 1] := Result[Index];
      Result[Index] := Swap;
      Dec(Index);
    end;
    Inc(Count);
  end;
  CloseFile(Handle);
  SetLength(Result, Count);
end;

function ReadKeyboardLayoutTable(const Name: string; out Table: TAbiKeyboardLayoutTable;
  out Problem: string): Boolean;
begin
  Result := ResolveKeyboardLayout(Name, @ReadKeyboardLayoutText, Table, Problem);
end;

function LoadKeyboardLayoutSlot(Slot: LongWord; const Table: TAbiKeyboardLayoutTable): LongInt;
begin
  Result := ErrorCodeOf(KernelLoadKeyboardLayout(Slot, @Table));
end;

function EmptyKeyboardLayoutSlot(Slot: LongWord): LongInt;
begin
  Result := ErrorCodeOf(KernelLoadKeyboardLayout(Slot, nil));
end;

end.
