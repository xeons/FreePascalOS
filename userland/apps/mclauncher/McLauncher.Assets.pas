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
  An asset index: an object whose "objects" member maps each asset's
  name to an object with its "hash" (SHA-1) and "size".
  Every asset (sounds, languages, ...) is stored and fetched by its
  SHA-1 (assets/objects/HH/HASH, resources.download.minecraft.net/HH/
  HASH); one stored under several names is fetched once.

  Old indexes want the assets under their names as well: "virtual":
  true (the "legacy" index of 1.6 and 1.7.2) in assets/virtual/INDEX/
  NAME, "map_to_resources": true (pre-1.6) in the game folder's
  resources/NAME; the game is pointed there (game_assets). Builds on the
  host too (tools/McLauncherTest).
}
unit McLauncher.Assets;

{$mode objfpc}
{$H+}

interface

type
  TAssetObject = record
    Hash: string;
    Size: Int64;
  end;
  TAssetObjects = array of TAssetObject;

  TNamedAsset = record
    Name: string;
    Hash: string;
    Size: Int64;
  end;
  TNamedAssets = array of TNamedAsset;

  { Where an index wants its assets by name (none, both False). }
  TAssetLayout = record
    Virtual: Boolean;
    MapToResources: Boolean;
    { Every name with its object, when one of the two is set; names that
      are not safe relative paths are left out. }
    Names: TNamedAssets;
  end;

{ The distinct objects of the index in Text; False and why when it is
  not one. }
function ParseAssetIndex(const Text: string; out Objects: TAssetObjects; out Problem: string): Boolean;

{ The layout of the index in Text (an index ParseAssetIndex took). }
function ParseAssetLayout(const Text: string; out Layout: TAssetLayout): Boolean;

{ Whether Text is a SHA-1 in hexadecimal (40 digits, lower case). }
function IsSha1Text(const Text: string): Boolean;

implementation

uses
  SysUtils,
  Json.Values,
  Json.Parsing,
  McLauncher.Paths;

function IsSha1Text(const Text: string): Boolean;
var
  Index: Integer;
begin
  if Length(Text) <> 40 then
    Exit(False);
  for Index := 1 to 40 do
    if not (Text[Index] in ['0'..'9', 'a'..'f']) then
      Exit(False);
  Result := True;
end;

procedure SortByHash(var Objects: TAssetObjects; First, Last: Integer);
var
  Left, Right: Integer;
  Pivot: string;
  Swap: TAssetObject;
begin
  while First < Last do
  begin
    Pivot := Objects[(First + Last) div 2].Hash;
    Left := First;
    Right := Last;
    while Left <= Right do
    begin
      while Objects[Left].Hash < Pivot do
        Inc(Left);
      while Objects[Right].Hash > Pivot do
        Dec(Right);
      if Left <= Right then
      begin
        Swap := Objects[Left];
        Objects[Left] := Objects[Right];
        Objects[Right] := Swap;
        Inc(Left);
        Dec(Right);
      end;
    end;
    { The smaller side by recursion, the larger by looping. }
    if Right - First < Last - Left then
    begin
      SortByHash(Objects, First, Right);
      First := Left;
    end
    else
    begin
      SortByHash(Objects, Left, Last);
      Last := Right;
    end;
  end;
end;

{ Sorted, each hash once. }
procedure KeepDistinct(var Objects: TAssetObjects);
var
  Index: Integer;
  Kept: Integer;
begin
  if Length(Objects) < 2 then
    Exit;
  SortByHash(Objects, 0, High(Objects));
  Kept := 1;
  for Index := 1 to High(Objects) do
    if Objects[Index].Hash <> Objects[Kept - 1].Hash then
    begin
      Objects[Kept] := Objects[Index];
      Inc(Kept);
    end;
  SetLength(Objects, Kept);
end;

function ParseAssetIndex(const Text: string; out Objects: TAssetObjects; out Problem: string): Boolean;
var
  Document: TJsonValue;
  Members: TJsonObject;
  Index: Integer;
  Item: TAssetObject;
begin
  Objects := nil;
  Problem := '';
  if not TryParseJson(Text, Document) then
  begin
    Problem := 'the asset index is not JSON';
    Exit(False);
  end;
  try
    Members := Document.GetObject('objects');
    if Members = nil then
    begin
      Problem := 'the asset index has no objects';
      Exit(False);
    end;
    SetLength(Objects, Members.Count);
    for Index := 0 to Members.Count - 1 do
    begin
      Item.Hash := LowerCase(Members.ValueAt[Index].GetString('hash', ''));
      Item.Size := Members.ValueAt[Index].GetInteger('size', -1);
      if not IsSha1Text(Item.Hash) then
      begin
        Problem := 'the asset index has a bad hash for ' + Members.Keys[Index];
        Objects := nil;
        Exit(False);
      end;
      Objects[Index] := Item;
    end;
    KeepDistinct(Objects);
    Result := True;
  finally
    Document.Free;
  end;
end;

function ParseAssetLayout(const Text: string; out Layout: TAssetLayout): Boolean;
var
  Document: TJsonValue;
  Members: TJsonObject;
  Index: Integer;
  Item: TNamedAsset;
begin
  Layout := Default(TAssetLayout);
  if not TryParseJson(Text, Document) then
    Exit(False);
  try
    Members := Document.GetObject('objects');
    if Members = nil then
      Exit(False);
    Layout.Virtual := Document.GetBoolean('virtual', False);
    Layout.MapToResources := Document.GetBoolean('map_to_resources', False);
    if Layout.Virtual or Layout.MapToResources then
      for Index := 0 to Members.Count - 1 do
      begin
        Item.Name := Members.Keys[Index];
        Item.Hash := LowerCase(Members.ValueAt[Index].GetString('hash', ''));
        Item.Size := Members.ValueAt[Index].GetInteger('size', -1);
        if not IsSha1Text(Item.Hash) or not IsSafeRelativePath(Item.Name) then
          Continue;
        SetLength(Layout.Names, Length(Layout.Names) + 1);
        Layout.Names[High(Layout.Names)] := Item;
      end;
    Result := True;
  finally
    Document.Free;
  end;
end;

end.
