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
  What the front ends offer to choose from:

    languages        a short list of tags and their own names
    regions          the countries of the time zone database's
                     iso3166.tab (a few without it)
    time zones       the database's zones (Sys.TimeZones), and those
                     of one country (zone.tab), the first of which is
                     the region's suggestion
    keyboard layouts the layout files (/lib/keyboard/layouts,
                     Sys.KeyboardLayoutFiles); a plan's are one or a
                     list ("de,us")
}
unit Installation.Choices;

{$mode objfpc}
{$H+}

interface

type
  TChoice = record
    Code: string;
    Name: string;
  end;
  TChoices = array of TChoice;

function LanguageChoices: TChoices;
function RegionChoices: TChoices;
function KeyboardLayoutChoices: TChoices;
{ What is wrong with the keyboard layouts Text names ("de,us"); '' for
  nothing. }
function KeyboardLayoutsProblem(const Text: string): string;
{ Every zone to choose from, by name. }
function TimeZoneChoices: TChoices;
{ The zones of country Region (zone.tab's order: the most populous
  first). }
function TimeZonesOfRegion(const Region: string): TChoices;
{ The index of Code in Choices; -1 if absent. }
function IndexOfChoice(const Choices: TChoices; const Code: string): Integer;
{ A keyboard layout and region that go with a language. }
function KeyboardLayoutOfLanguage(const Language: string): string;
function RegionOfLanguage(const Language: string): string;

implementation

uses
  SysUtils,
  Classes,
  Sys.Keyboard,
  Sys.KeyboardLayoutFiles,
  Sys.TimeZones,
  Configuration.KeyboardSettings;

const
  ZoneInfoFolder = '/usr/share/zoneinfo';
  LanguageCount = 12;
  Languages: array[0..LanguageCount - 1, 0..3] of string = (
    ('en', 'English', 'us', 'US'),
    ('de', 'Deutsch', 'de', 'DE'),
    ('fr', 'Français', 'fr', 'FR'),
    ('es', 'Español', 'es', 'ES'),
    ('it', 'Italiano', 'it', 'IT'),
    ('nl', 'Nederlands', 'us', 'NL'),
    ('pt', 'Português', 'pt', 'PT'),
    ('sv', 'Svenska', 'se', 'SE'),
    ('pl', 'Polski', 'pl', 'PL'),
    ('en-GB', 'English (United Kingdom)', 'uk', 'GB'),
    ('fr-CA', 'Français (Canada)', 'fr-ca', 'CA'),
    ('de-CH', 'Deutsch (Schweiz)', 'de-ch', 'CH'));
  FallbackRegions: array[0..9, 0..1] of string = (
    ('AU', 'Australia'), ('CA', 'Canada'), ('DE', 'Germany'), ('ES', 'Spain'), ('FR', 'France'),
    ('GB', 'Britain (UK)'), ('IT', 'Italy'), ('JP', 'Japan'), ('NL', 'Netherlands'), ('US', 'United States'));

procedure AddChoice(var Choices: TChoices; const Code, Name: string);
begin
  SetLength(Choices, Length(Choices) + 1);
  Choices[High(Choices)].Code := Code;
  Choices[High(Choices)].Name := Name;
end;

function LanguageChoices: TChoices;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to LanguageCount - 1 do
    AddChoice(Result, Languages[Index, 0], Languages[Index, 1]);
end;

function LanguageRow(const Language: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to LanguageCount - 1 do
    if SameText(Languages[Index, 0], Language) then
      Exit(Index);
  Result := 0;
end;

function KeyboardLayoutOfLanguage(const Language: string): string;
begin
  Result := Languages[LanguageRow(Language), 2];
end;

function RegionOfLanguage(const Language: string): string;
begin
  Result := Languages[LanguageRow(Language), 3];
end;

{ The lines of a database file that are not comments, split at tabs. }
function ReadTable(const Name: string): TStringList;
var
  Lines: TStringList;
  Line: string;
begin
  Result := TStringList.Create;
  if not FileExists(ZoneInfoFolder + '/' + Name) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(ZoneInfoFolder + '/' + Name);
    except
      Lines.Clear;
    end;
    for Line in Lines do
      if (Line <> '') and (Line[1] <> '#') then
        Result.Add(Line);
  finally
    Lines.Free;
  end;
end;

function RegionChoices: TChoices;
var
  Table: TStringList;
  Fields: TStringArray;
  Line: string;
  Index: Integer;
begin
  Result := nil;
  Table := ReadTable('iso3166.tab');
  try
    Table.Sort;
    for Line in Table do
    begin
      Fields := Line.Split([#9]);
      if Length(Fields) >= 2 then
        AddChoice(Result, Fields[0], Fields[1]);
    end;
  finally
    Table.Free;
  end;
  if Result = nil then
    for Index := 0 to High(FallbackRegions) do
      AddChoice(Result, FallbackRegions[Index, 0], FallbackRegions[Index, 1]);
end;

function TimeZonesOfRegion(const Region: string): TChoices;
var
  Table: TStringList;
  Fields: TStringArray;
  Line: string;
begin
  Result := nil;
  Table := ReadTable('zone.tab');
  try
    for Line in Table do
    begin
      Fields := Line.Split([#9]);
      if (Length(Fields) >= 3) and SameText(Fields[0], Region) then
      begin
        if Length(Fields) >= 4 then
          AddChoice(Result, Fields[2], Fields[3])
        else
          AddChoice(Result, Fields[2], '');
      end;
    end;
  finally
    Table.Free;
  end;
end;

function TimeZoneChoices: TChoices;
var
  Names: TStringList;
  Index: Integer;
  Zone: PTimeZone;
begin
  Result := nil;
  Names := TStringList.Create;
  try
    for Index := 0 to TimeZoneCount - 1 do
    begin
      Zone := TimeZoneAt(Index);
      if Zone <> nil then
        Names.Add(Zone^.Name);
    end;
    Names.Sort;
    for Index := 0 to Names.Count - 1 do
      AddChoice(Result, Names[Index], Names[Index]);
  finally
    Names.Free;
  end;
end;

function KeyboardLayoutChoices: TChoices;
var
  Listing: TKeyboardLayoutListing;
begin
  Result := nil;
  for Listing in ListKeyboardLayoutFiles do
    AddChoice(Result, Listing.Name, Listing.Description);
  if Result = nil then
    AddChoice(Result, 'us', 'English (US)');
end;

function KeyboardLayoutsProblem(const Text: string): string;
var
  Names: TStringArray;
  Name: string;
begin
  Names := SplitLayoutNames(Text);
  if Length(Names) = 0 then
    Exit('which keyboard layout?');
  for Name in Names do
    if not IsKnownLayout(Name) then
      Exit('there is no keyboard layout ' + Name + ' (keyboard list names them)');
  Result := '';
end;

function IndexOfChoice(const Choices: TChoices; const Code: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Choices) do
    if SameText(Choices[Index].Code, Code) then
      Exit(Index);
  Result := -1;
end;

end.
