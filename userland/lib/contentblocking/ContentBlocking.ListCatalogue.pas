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
  The catalogue of filter lists (userland/data/contentblocking/
  filter-lists.list, /lib/contentblocking/filter-lists.list on the
  system): uBO's assets.json with each list's licence checked. One list a
  line, fields separated by " | ":

    id | group | default | bundled | licence | title | URL | update days

  Lists the user adds by address are catalogue entries too, in the group
  "Custom", with the address as their id.
}
unit ContentBlocking.ListCatalogue;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes;

const
  CustomListGroup = 'Custom';
  { uBO's EXPIRES_DEFAULT. }
  DefaultUpdateDays = 7;

type
  TFilterListEntry = record
    Id: string;
    Group: string;
    { On in a new profile (uBO's default set). }
    OnByDefault: Boolean;
    { Its licence lets the system carry it (compiled into the default
      image); the others are only ever downloaded by the browser. }
    Bundled: Boolean;
    Licence: string;
    Title: string;
    Url: string;
    UpdateDays: LongInt;
    { Added by the user (by its address). }
    Custom: Boolean;
  end;

  TFilterListEntries = array of TFilterListEntry;

  TFilterListCatalogue = class
  private
    FEntries: TFilterListEntries;
  public
    { Reads catalogue text (comments and blank lines skipped). }
    procedure LoadText(const Text: string);
    function LoadFile(const FileName: string): Boolean;
    function Count: Integer;
    function Entry(Index: Integer): TFilterListEntry;
    function IndexOf(const Id: string): Integer;
    { Adds a list the user gave by address (False when already there). }
    function AddCustom(const Url, Title: string): Boolean;
    procedure RemoveCustom(const Id: string);
    { The groups, in the order of their first list. }
    function Groups: TStringArray;
    property Entries: TFilterListEntries read FEntries;
  end;

{ One catalogue line; False when it is not one. }
function ParseCatalogueLine(const Line: string; out Entry: TFilterListEntry): Boolean;
{ An address the user may add: http or https. }
function IsListAddress(const Text: string): Boolean;

implementation

function SplitFields(const Line: string): TStringArray;
var
  Rest: string;
  Bar, Count: Integer;
begin
  Result := nil;
  Count := 0;
  Rest := Line;
  repeat
    Bar := Pos(' | ', Rest);
    SetLength(Result, Count + 1);
    if Bar = 0 then
      Result[Count] := Trim(Rest)
    else
    begin
      Result[Count] := Trim(Copy(Rest, 1, Bar - 1));
      Rest := Copy(Rest, Bar + 3, Length(Rest));
    end;
    Inc(Count);
  until Bar = 0;
end;

function ParseCatalogueLine(const Line: string; out Entry: TFilterListEntry): Boolean;
var
  Fields: TStringArray;
  Text: string;
begin
  Entry := Default(TFilterListEntry);
  Text := Trim(Line);
  if (Text = '') or (Text[1] = '#') then
    Exit(False);
  Fields := SplitFields(Text);
  if Length(Fields) < 8 then
    Exit(False);
  Entry.Id := Fields[0];
  Entry.Group := Fields[1];
  Entry.OnByDefault := Fields[2] = 'yes';
  Entry.Bundled := Fields[3] = 'yes';
  Entry.Licence := Fields[4];
  Entry.Title := Fields[5];
  Entry.Url := Fields[6];
  Entry.UpdateDays := StrToIntDef(Fields[7], DefaultUpdateDays);
  if Entry.UpdateDays <= 0 then
    Entry.UpdateDays := DefaultUpdateDays;
  Result := (Entry.Id <> '') and (Entry.Url <> '');
end;

function IsListAddress(const Text: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Trim(Text));
  Result := ((Copy(Lower, 1, 7) = 'http://') and (Length(Lower) > 7)) or
    ((Copy(Lower, 1, 8) = 'https://') and (Length(Lower) > 8));
  if Result then
    Result := (Pos(' ', Trim(Text)) = 0) and (Pos('|', Text) = 0);
end;

procedure TFilterListCatalogue.LoadText(const Text: string);
var
  Lines: TStringList;
  Index: Integer;
  Item: TFilterListEntry;
begin
  FEntries := nil;
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
      if ParseCatalogueLine(Lines[Index], Item) and (IndexOf(Item.Id) < 0) then
      begin
        SetLength(FEntries, Length(FEntries) + 1);
        FEntries[High(FEntries)] := Item;
      end;
  finally
    Lines.Free;
  end;
end;

function TFilterListCatalogue.LoadFile(const FileName: string): Boolean;
var
  Lines: TStringList;
begin
  Result := False;
  if not FileExists(FileName) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(FileName);
    except
      on Exception do
        Exit;
    end;
    LoadText(Lines.Text);
    Result := True;
  finally
    Lines.Free;
  end;
end;

function TFilterListCatalogue.Count: Integer;
begin
  Result := Length(FEntries);
end;

function TFilterListCatalogue.Entry(Index: Integer): TFilterListEntry;
begin
  Result := FEntries[Index];
end;

function TFilterListCatalogue.IndexOf(const Id: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FEntries) do
    if FEntries[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

function TFilterListCatalogue.AddCustom(const Url, Title: string): Boolean;
var
  Item: TFilterListEntry;
begin
  if not IsListAddress(Url) or (IndexOf(Trim(Url)) >= 0) then
    Exit(False);
  Item := Default(TFilterListEntry);
  Item.Id := Trim(Url);
  Item.Group := CustomListGroup;
  Item.Url := Trim(Url);
  if Title <> '' then
    Item.Title := Title
  else
    Item.Title := Trim(Url);
  Item.Licence := 'as its author gives it';
  Item.UpdateDays := DefaultUpdateDays;
  Item.Custom := True;
  SetLength(FEntries, Length(FEntries) + 1);
  FEntries[High(FEntries)] := Item;
  Result := True;
end;

procedure TFilterListCatalogue.RemoveCustom(const Id: string);
var
  Index, Last: Integer;
begin
  Index := IndexOf(Id);
  if (Index < 0) or not FEntries[Index].Custom then
    Exit;
  Last := High(FEntries);
  while Index < Last do
  begin
    FEntries[Index] := FEntries[Index + 1];
    Inc(Index);
  end;
  SetLength(FEntries, Last);
end;

function TFilterListCatalogue.Groups: TStringArray;
var
  Index, Known: Integer;
  Found: Boolean;
begin
  Result := nil;
  for Index := 0 to High(FEntries) do
  begin
    Found := False;
    for Known := 0 to High(Result) do
      if Result[Known] = FEntries[Index].Group then
      begin
        Found := True;
        Break;
      end;
    if not Found then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := FEntries[Index].Group;
    end;
  end;
end;

end.
