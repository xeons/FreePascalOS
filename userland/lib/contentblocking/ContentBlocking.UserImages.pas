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
  The user's filter image: the lists chosen in the browser's settings
  (each from the profile's download, or the system's copy until there is
  one) and "My filters", compiled into one image as the default image is
  at build time. uBO's own lists are trusted (their trusted-only
  scriptlets apply); "My filters" are when the user allows it (uBO's
  "Allow custom filters requiring trust", off by default).

  The image's signature (the lists, their download times and a hash of
  My filters) says whether a compiled image is still current.
}
unit ContentBlocking.UserImages;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.ListCompiler;

const
  MyFiltersListName = 'user-filters';
  UserImageFileName = 'user-filters.image';

type
  TUserListSource = record
    Id: string;
    Text: string;
    { When the text was downloaded (0: the system's copy). }
    WriteTime: Int64;
  end;

  TUserListSources = array of TUserListSource;

  TUserImageResult = record
    Bytes: TBytes;
    Statistics: TCompileStatistics;
    Lists: Integer;
  end;

{ uBO's own lists may use trusted-only filters. }
function IsTrustedListId(const Id: string): Boolean;
function CompileUserImage(const Sources: TUserListSources; const MyFilters: string; TrustMyFilters: Boolean): TUserImageResult;
{ A line naming what the image was compiled from. }
function UserImageSignature(const Sources: TUserListSources; const MyFilters: string; TrustMyFilters: Boolean): string;

implementation

uses
  ContentBlocking.Hashing;

function IsTrustedListId(const Id: string): Boolean;
begin
  Result := Copy(Id, 1, 7) = 'ublock-';
end;

function CompileUserImage(const Sources: TUserListSources; const MyFilters: string; TrustMyFilters: Boolean): TUserImageResult;
var
  Compiler: TFilterListCompiler;
  Index: Integer;
begin
  Result := Default(TUserImageResult);
  Compiler := TFilterListCompiler.Create;
  try
    for Index := 0 to High(Sources) do
      if Sources[Index].Text <> '' then
      begin
        Compiler.AddList(Sources[Index].Id, Sources[Index].Text, IsTrustedListId(Sources[Index].Id));
        Inc(Result.Lists);
      end;
    { My filters last, as uBO compiles them. }
    if Trim(MyFilters) <> '' then
    begin
      Compiler.AddList(MyFiltersListName, MyFilters, TrustMyFilters);
      Inc(Result.Lists);
    end;
    Result.Bytes := Compiler.Compile;
    Result.Statistics := Compiler.Statistics;
  finally
    Compiler.Free;
  end;
end;

function UserImageSignature(const Sources: TUserListSources; const MyFilters: string; TrustMyFilters: Boolean): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Sources) do
    Result := Result + Sources[Index].Id + '@' + IntToStr(Sources[Index].WriteTime) + ',';
  Result := Result + 'my=' + IntToHex(HashString64(MyFilters), 16);
  if TrustMyFilters then
    Result := Result + ',trusted';
end;

end.
