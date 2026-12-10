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

  The resource semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  The resources an image carries: uBO's redirect resources (its
  web_accessible_resources: noop.js, 1x1.gif, the google-analytics
  stubs...) that "$redirect=" serves in place of a blocked request, and
  its scriptlets ("+js()"), each by name and by its aliases.

  A redirect is served as a data: URL of the resource (base64), made
  once per resource. Names are as uBO's: "noop.js", "1x1.gif"; a
  scriptlet's token gets ".js" when it has none ("set-constant" is
  "set-constant.js").
}
unit ContentBlocking.Resources;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.ImageFormat,
  ContentBlocking.Images;

type
  TCosmeticStringList = array of string;

  { A resource as the compiler is given it. }
  TFilterResource = record
    Name: string;
    { Comma-separated. }
    Aliases: string;
    MimeType: string;
    Body: string;
    { Scriptlets: the names of the functions it needs, comma-separated. }
    Dependencies: string;
    { Scriptlets: the name of its function in Body. }
    FunctionName: string;
    Flags: LongWord;
  end;
  TFilterResourceArray = array of TFilterResource;

  TResourceCatalog = class
  private
    FImage: TFilterImage;
    FNames: array of string;
    FIndices: array of Integer;
    FDataUrls: array of string;
    function IndexOfToken(const Token: string): Integer;
  public
    constructor Create(Image: TFilterImage);
    { The resource named Token (or an alias of it); -1: none. }
    function Find(const Token: string): Integer;
    { The scriptlet Token names ("abort-on-property-read",
      "aopr.js"...); -1: none. }
    function FindScriptlet(const Token: string): Integer;
    { A redirect resource "$redirect=Token" may serve; -1: none. }
    function FindRedirect(const Token: string): Integer;
    function Name(Index: Integer): string;
    function Flags(Index: Integer): LongWord;
    function MimeType(Index: Integer): string;
    function Body(Index: Integer): string;
    function FunctionName(Index: Integer): string;
    function Dependencies(Index: Integer): TCosmeticStringList;
    { "data:MIME;base64,...". }
    function DataUrl(Index: Integer): string;
    function Count: Integer;
  end;

function Base64Encode(const Data: string): string;
{ Splits "a,b,c" (spaces trimmed, empty items dropped). }
function SplitNames(const Text: string): TCosmeticStringList;

implementation

const
  Base64Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function Base64Encode(const Data: string): string;
var
  Index, Place: Integer;
  Triple: LongWord;
  Remaining: Integer;
begin
  Result := '';
  SetLength(Result, ((Length(Data) + 2) div 3) * 4);
  Place := 1;
  Index := 1;
  while Index <= Length(Data) do
  begin
    Remaining := Length(Data) - Index + 1;
    Triple := LongWord(Ord(Data[Index])) shl 16;
    if Remaining > 1 then
      Triple := Triple or (LongWord(Ord(Data[Index + 1])) shl 8);
    if Remaining > 2 then
      Triple := Triple or LongWord(Ord(Data[Index + 2]));
    Result[Place] := Base64Alphabet[(Triple shr 18) and 63 + 1];
    Result[Place + 1] := Base64Alphabet[(Triple shr 12) and 63 + 1];
    if Remaining > 1 then
      Result[Place + 2] := Base64Alphabet[(Triple shr 6) and 63 + 1]
    else
      Result[Place + 2] := '=';
    if Remaining > 2 then
      Result[Place + 3] := Base64Alphabet[Triple and 63 + 1]
    else
      Result[Place + 3] := '=';
    Inc(Place, 4);
    Inc(Index, 3);
  end;
end;

function SplitNames(const Text: string): TCosmeticStringList;
var
  Start, Index: Integer;
  Item: string;
begin
  Result := nil;
  Start := 1;
  for Index := 1 to Length(Text) + 1 do
    if (Index > Length(Text)) or (Text[Index] = ',') then
    begin
      Item := Trim(Copy(Text, Start, Index - Start));
      Start := Index + 1;
      if Item = '' then
        Continue;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Item;
    end;
end;

constructor TResourceCatalog.Create(Image: TFilterImage);
var
  Index, AliasIndex: Integer;
  Resource: PImageResource;
  Aliases: TCosmeticStringList;

  procedure AddName(const Text: string; Number: Integer);
  begin
    SetLength(FNames, Length(FNames) + 1);
    SetLength(FIndices, Length(FIndices) + 1);
    FNames[High(FNames)] := Text;
    FIndices[High(FIndices)] := Number;
  end;

begin
  inherited Create;
  FImage := Image;
  if Image = nil then
    Exit;
  SetLength(FDataUrls, Image.ResourceCount);
  for Index := 0 to Integer(Image.ResourceCount) - 1 do
  begin
    Resource := Image.Resource(Index);
    AddName(Image.Text(Resource^.Name), Index);
    Aliases := SplitNames(Image.Text(Resource^.Aliases));
    for AliasIndex := 0 to High(Aliases) do
      AddName(Aliases[AliasIndex], Index);
  end;
end;

function TResourceCatalog.Count: Integer;
begin
  if FImage = nil then
    Result := 0
  else
    Result := FImage.ResourceCount;
end;

function TResourceCatalog.IndexOfToken(const Token: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FNames) do
    if FNames[Index] = Token then
      Exit(FIndices[Index]);
  Result := -1;
end;

function TResourceCatalog.Find(const Token: string): Integer;
begin
  Result := IndexOfToken(Token);
end;

function TResourceCatalog.FindScriptlet(const Token: string): Integer;
var
  Wanted: string;
begin
  Wanted := Trim(Token);
  if (Length(Wanted) < 3) or (Copy(Wanted, Length(Wanted) - 2, 3) <> '.js') then
    Wanted := Wanted + '.js';
  Result := IndexOfToken(Wanted);
  if (Result >= 0) and ((Flags(Result) and ResourceScriptlet) = 0) then
    Result := -1;
end;

function TResourceCatalog.FindRedirect(const Token: string): Integer;
begin
  Result := IndexOfToken(Trim(Token));
  if (Result >= 0) and ((Flags(Result) and ResourceRedirectable) = 0) then
    Result := -1;
end;

function TResourceCatalog.Name(Index: Integer): string;
begin
  Result := FImage.Text(FImage.Resource(Index)^.Name);
end;

function TResourceCatalog.Flags(Index: Integer): LongWord;
begin
  Result := FImage.Resource(Index)^.Flags;
end;

function TResourceCatalog.MimeType(Index: Integer): string;
begin
  Result := FImage.Text(FImage.Resource(Index)^.MimeType);
end;

function TResourceCatalog.Body(Index: Integer): string;
begin
  Result := FImage.Text(FImage.Resource(Index)^.Body);
end;

function TResourceCatalog.FunctionName(Index: Integer): string;
begin
  Result := FImage.Text(FImage.Resource(Index)^.FunctionName);
end;

function TResourceCatalog.Dependencies(Index: Integer): TCosmeticStringList;
begin
  Result := SplitNames(FImage.Text(FImage.Resource(Index)^.Dependencies));
end;

function TResourceCatalog.DataUrl(Index: Integer): string;
begin
  if FDataUrls[Index] = '' then
    FDataUrls[Index] := 'data:' + MimeType(Index) + ';base64,' + Base64Encode(Body(Index));
  Result := FDataUrls[Index];
end;

end.
