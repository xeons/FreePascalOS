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
  Every installed font family, by name: what a font dialog lists and a
  toolkit's fonts ask for ("Liberation Serif", "Noto Sans", or a generic
  name the font configuration knows, "monospace", "serif").

  The families are the folders of /lib/fonts (InstalledFamilyNames
  gives them as names to show: "liberation-serif" is "Liberation
  Serif", Font.Configuration's FamilyDirectoryName the other way). A
  name that is no folder is looked up in the font configuration
  (/etc/fonts.conf: aliases and generic families) and its first family
  that is installed is taken. Each family is listed once, the first
  time a face of it is wanted, and its faces are picked by size at the
  DPI of the window being served (Windowing.Connection), with its own
  bold and italic faces where its files have them (NamedFontFace says
  whether the italic is real, or should be slanted).
}
unit Windowing.FontFamilies;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.Faces;

{ The installed families' names, sorted. }
function InstalledFamilyNames: TStringArray;
{ Whether Name is a family that is installed, or stands for one. }
function FamilyIsInstalled(const Name: string): Boolean;
{ The face of family Name for PointTenths tenths of a point, bold or
  not; Italic asks for its italic face and says whether it got one (if
  not, the face is upright and the caller slants it). Nil if no family
  answers to Name. }
function NamedFontFace(const Name: string; PointTenths: LongWord; Bold: Boolean; var Italic: Boolean): PFontFace;
{ Whether family Name has every size (outlines), not just some. }
function NamedFamilyIsScalable(const Name: string): Boolean;
{ "liberation-serif" as a name to show: "Liberation Serif". }
function FamilyDisplayName(const DirectoryName: string): string;

implementation

uses
  Classes,
  Abi.SystemCalls,
  Sys.Files,
  Font.Text,
  Font.Files,
  Font.Configuration,
  Windowing.Connection;

type
  PFontSet = ^TFontSet;

  TNamedFamily = record
    Directory: string;
    Fonts: TFontSet;
    Available: Boolean;
  end;

var
  Families: array of TNamedFamily;
  Names: TStringArray;
  NamesListed: Boolean;

function FamilyDisplayName(const DirectoryName: string): string;
var
  Index: LongInt;
  StartOfWord: Boolean;
begin
  Result := DirectoryName;
  StartOfWord := True;
  for Index := 1 to Length(Result) do
  begin
    if Result[Index] = '-' then
    begin
      Result[Index] := ' ';
      StartOfWord := True;
      Continue;
    end;
    if StartOfWord then
      Result[Index] := UpCase(Result[Index]);
    StartOfWord := False;
  end;
end;

function InstalledFamilyNames: TStringArray;
var
  Handle: Int64;
  Entry: TDirectoryEntry;
  Name: string;
  List: TStringList;
  Index: LongInt;
begin
  if NamesListed then
    Exit(Names);
  NamesListed := True;
  List := TStringList.Create;
  try
    Handle := OpenFile(PChar(FontDirectory), OpenRead);
    if Handle >= 0 then
    begin
      while ReadDirectoryEntry(Handle, Entry) do
      begin
        Name := PChar(@Entry.Name[0]);
        if (Entry.Kind = KindDirectory) and (Name <> '') and (Name[1] <> '.') then
          List.Add(FamilyDisplayName(Name));
      end;
      CloseFile(Handle);
    end;
    List.Sort;
    SetLength(Names, List.Count);
    for Index := 0 to List.Count - 1 do
      Names[Index] := List[Index];
  finally
    List.Free;
  end;
  Result := Names;
end;

{ The family whose folder is Directory, listed now if it was not; nil if
  it has no fonts. }
function FamilyInDirectory(const Directory: string): PFontSet;
var
  Index: LongInt;
begin
  for Index := 0 to High(Families) do
    if Families[Index].Directory = Directory then
    begin
      if Families[Index].Available then
        Exit(@Families[Index].Fonts);
      Exit(nil);
    end;
  Index := Length(Families);
  SetLength(Families, Index + 1);
  Families[Index].Directory := Directory;
  Families[Index].Available := LoadFontFamily(Directory, Families[Index].Fonts);
  if Families[Index].Available then
    Result := @Families[Index].Fonts
  else
    Result := nil;
end;

{ The fonts Name stands for: its own folder, else the first installed
  family the configuration gives for it. }
function FontsNamed(const Name: string): PFontSet;
var
  Aliases: TFamilyList;
  Index: LongInt;
begin
  Result := nil;
  if Name = '' then
    Exit;
  Result := FamilyInDirectory(FamilyDirectoryName(Name));
  if Result <> nil then
    Exit;
  Aliases := SystemFontConfiguration.FamiliesFor(Name);
  for Index := 0 to High(Aliases) do
  begin
    Result := FamilyInDirectory(FamilyDirectoryName(Aliases[Index]));
    if Result <> nil then
      Exit;
  end;
end;

function FamilyIsInstalled(const Name: string): Boolean;
begin
  Result := FontsNamed(Name) <> nil;
end;

function NamedFontFace(const Name: string; PointTenths: LongWord; Bold: Boolean; var Italic: Boolean): PFontFace;
var
  Fonts: PFontSet;
begin
  Fonts := FontsNamed(Name);
  if Fonts = nil then
  begin
    Italic := False;
    Exit(nil);
  end;
  Result := SelectStyledFace(Fonts^, PointTenths, DisplayDpi, Bold, Italic);
end;

function NamedFamilyIsScalable(const Name: string): Boolean;
var
  Fonts: PFontSet;
begin
  Fonts := FontsNamed(Name);
  Result := (Fonts <> nil) and FontSetIsScalable(Fonts^);
end;

end.
