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
  Where the content blocker keeps what the user chose. The settings
  (group ContentBlocker of the user's settings): ShowBadge (the blocked
  count on the toolbar button), LargeMediaSize (kilobytes for
  "no-large-media"), TrustMyFilters (My filters may use trusted-only
  filters), AutoUpdate (lists are updated on their schedule) and
  TotalBlocked. The rest is in the profile's folder contentblocking/:

    lists.state        each list's state (ContentBlocking.ListSchedule)
    custom-lists.txt   the addresses of lists the user added
    my-filters.txt     the user's own filters
    my-rules.txt       the permanent switches and dynamic rules
    trusted-sites.txt  the trusted site directives
    lists/             the lists as downloaded
    user-filters-N.image, image.signature   the user's compiled image
}
unit Browser.BlockerStore;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes;

const
  SystemFiltersFolder = '/lib/contentblocking/';
  SystemCatalogueFile = SystemFiltersFolder + 'filter-lists.list';
  SystemListsFolder = SystemFiltersFolder + 'lists/';

type
  TBlockerSettings = record
    ShowBadge: Boolean;
    LargeMediaKilobytes: LongInt;
    TrustMyFilters: Boolean;
    AutoUpdate: Boolean;
    TotalBlocked: Int64;
  end;

function DefaultBlockerSettings: TBlockerSettings;
function LoadBlockerSettings: TBlockerSettings;
procedure SaveBlockerSettings(constref Settings: TBlockerSettings);
{ The profile's contentblocking folder (made when missing), with "/". }
function BlockerFolder: string;
function ReadBlockerFile(const Name: string): string;
procedure WriteBlockerFile(const Name, Text: string);
{ Where a list's download is kept (custom lists by a hash of their
  address). }
function ListCacheFile(const Id: string): string;
{ The system's copy of a bundled list ('' when there is none). }
function SystemListFile(const Id: string): string;
function ReadTextFile(const FileName: string): string;
procedure WriteTextFile(const FileName, Text: string);

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  ContentBlocking.Hashing,
  ContentBlocking.Firewall,
  Browser.Profile;

const
  Group = 'ContentBlocker/';

function DefaultBlockerSettings: TBlockerSettings;
begin
  Result := Default(TBlockerSettings);
  Result.ShowBadge := True;
  Result.LargeMediaKilobytes := DefaultLargeMediaKilobytes;
  Result.TrustMyFilters := False;
  Result.AutoUpdate := True;
end;

function LoadBlockerSettings: TBlockerSettings;
var
  Store: TSettings;
  Defaults: TBlockerSettings;
begin
  Defaults := DefaultBlockerSettings;
  Result := Defaults;
  Store := OpenSettings;
  try
    Result.ShowBadge := Store.ReadBoolean(Group + 'ShowBadge', Defaults.ShowBadge);
    Result.LargeMediaKilobytes := Store.ReadIntegerWithin(Group + 'LargeMediaSize', Defaults.LargeMediaKilobytes,
      0, 1024 * 1024);
    Result.TrustMyFilters := Store.ReadBoolean(Group + 'TrustMyFilters', Defaults.TrustMyFilters);
    Result.AutoUpdate := Store.ReadBoolean(Group + 'AutoUpdate', Defaults.AutoUpdate);
    Result.TotalBlocked := Store.ReadInteger(Group + 'TotalBlocked', 0);
  finally
    Store.Free;
  end;
end;

procedure SaveBlockerSettings(constref Settings: TBlockerSettings);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteBoolean(Group + 'ShowBadge', Settings.ShowBadge);
    Store.WriteInteger(Group + 'LargeMediaSize', Settings.LargeMediaKilobytes);
    Store.WriteBoolean(Group + 'TrustMyFilters', Settings.TrustMyFilters);
    Store.WriteBoolean(Group + 'AutoUpdate', Settings.AutoUpdate);
    Store.WriteInteger(Group + 'TotalBlocked', Settings.TotalBlocked);
  finally
    Store.Free;
  end;
end;

function BlockerFolder: string;
begin
  Result := ProfileFile('contentblocking') + '/';
  ForceDirectories(Result + 'lists');
end;

function ReadTextFile(const FileName: string): string;
var
  Stream: TFileStream;
begin
  Result := '';
  if not FileExists(FileName) then
    Exit;
  try
    Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Result, Stream.Size);
      if Length(Result) > 0 then
        Stream.ReadBuffer(Result[1], Length(Result));
    finally
      Stream.Free;
    end;
  except
    on Exception do
      Result := '';
  end;
end;

procedure WriteTextFile(const FileName, Text: string);
var
  Stream: TFileStream;
  Temporary: string;
begin
  { Written beside, then put in place: a reader never sees half. }
  Temporary := FileName + '.new';
  try
    Stream := TFileStream.Create(Temporary, fmCreate);
    try
      if Length(Text) > 0 then
        Stream.WriteBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
    if FileExists(FileName) then
      DeleteFile(FileName);
    RenameFile(Temporary, FileName);
  except
    on Error: Exception do
      WriteLn(StdErr, '[blocker] cannot write ', FileName, ': ', Error.Message);
  end;
end;

function ReadBlockerFile(const Name: string): string;
begin
  Result := ReadTextFile(BlockerFolder + Name);
end;

procedure WriteBlockerFile(const Name, Text: string);
begin
  WriteTextFile(BlockerFolder + Name, Text);
end;

function SafeName(const Id: string): Boolean;
var
  Index: Integer;
begin
  Result := (Id <> '') and (Length(Id) < 64);
  for Index := 1 to Length(Id) do
    if not (Id[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.']) then
      Exit(False);
  if Result then
    Result := Id[1] <> '.';
end;

function ListCacheFile(const Id: string): string;
begin
  if SafeName(Id) then
    Result := BlockerFolder + 'lists/' + Id + '.txt'
  else
    Result := BlockerFolder + 'lists/custom-' + IntToHex(HashString64(Id), 16) + '.txt';
end;

function SystemListFile(const Id: string): string;
begin
  Result := '';
  if SafeName(Id) and FileExists(SystemListsFolder + Id + '.txt') then
    Result := SystemListsFolder + Id + '.txt';
end;

end.
