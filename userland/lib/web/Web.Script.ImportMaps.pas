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
  Import maps (HTML 8.1.5.x): a document's <script type=importmap>
  entries, merged as the maps arrive (an entry already there wins), and
  module specifier resolution through them: the most specific scope
  that covers the referrer first, then the top-level imports; an exact
  key, else the longest key ending in "/" that the specifier starts
  with. The JSON is read by the caller (the script engine's JSON.parse)
  and handed over as triples.
}
unit Web.Script.ImportMaps;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Url.Records;

type
  TImportMapResult = (ImportNoMatch, ImportResolved, ImportBlocked);

  TImportMapEntry = record
    { The scope's URL ('' for the top-level imports). }
    Scope: string;
    { The normalized specifier key. }
    Key: string;
    { The address; '' when null (the specifier is blocked). }
    Address: string;
    { The map it came from (BeginMap's count). }
    Map: Integer;
  end;

  { A resolution already made (HTML's resolved module set): the
    referrer's base URL and the normalized specifier. }
  TResolvedModule = record
    BaseUrl: string;
    Specifier: string;
  end;

  TImportMap = class
  private
    FEntries: array of TImportMapEntry;
    FMapCount: Integer;
    FResolved: array of TResolvedModule;
    { The map's "integrity" section: URL, #1, metadata (the first map
      that names a URL wins). }
    FIntegrity: TStringList;
    { FResolved's pairs as base, #1, specifier (sorted, for NoteResolved). }
    FResolvedKeys: TStringList;
    function ChangesResolved(constref Entry: TImportMapEntry): Boolean;
    function IndexOf(const Scope, Key: string): Integer;
    { Prefix: "/"-ending keys may match (a bare specifier or a special
      URL's, not another URL: about:, blob:, data:). }
    function MatchIn(const Scope, Normalized: string; Prefix: Boolean; out Url: string): TImportMapResult;
  public
    { Adds an entry of a map read against Base: Scope '' for "imports",
      else a key of "scopes"; ValueIsString False for a value that is
      not a string (null). }
    procedure AddEntry(const Scope, Key, Value: string; ValueIsString: Boolean; constref Base: TUrlRecord;
      IsScope: Boolean = False);
    { The entries added next are a new map's: within one map a later
      entry for the same key replaces an earlier one; an entry of an
      earlier map is kept. }
    procedure BeginMap;
    { An entry of the "integrity" section: Key a URL-like specifier
      against Base, Metadata its integrity metadata. }
    procedure AddIntegrity(const Key, Metadata: string; constref Base: TUrlRecord);
    { The integrity metadata the maps give for a module's URL ('' when
      none). }
    function IntegrityFor(const Url: string): string;
    { Notes a resolution made, which a later map may not change. }
    procedure NoteResolved(const BaseUrl, Specifier: string);
    destructor Destroy; override;
    function IsEmpty: Boolean;
    { Resolves Specifier from a module at Referrer (relative ones
      against ReferrerBase); Url is the result when ImportResolved. }
    function Resolve(const Specifier, Referrer: string; constref ReferrerBase: TUrlRecord;
      out Url: string): TImportMapResult;
  end;

{ "/x", "./x", "../x" (resolved against a base). }
function IsRelativeSpecifier(const Specifier: string): Boolean;
{ A URL-like specifier parsed (relative ones against Base); False for a bare one. }
function ParseUrlLike(const Specifier: string; constref Base: TUrlRecord; out Url: TUrlRecord): Boolean;

implementation

uses
  Url.Parser;

function IsRelativeSpecifier(const Specifier: string): Boolean;
begin
  Result := (Copy(Specifier, 1, 1) = '/') or (Copy(Specifier, 1, 2) = './') or (Copy(Specifier, 1, 3) = '../');
end;

function ParseUrlLike(const Specifier: string; constref Base: TUrlRecord; out Url: TUrlRecord): Boolean;
begin
  if IsRelativeSpecifier(Specifier) then
    Result := ParseUrl(Specifier, Base, Url)
  else
    Result := ParseUrl(Specifier, Url);
end;

function EndsWithSlash(const Text: string): Boolean;
begin
  Result := (Text <> '') and (Text[Length(Text)] = '/');
end;

function StartsWith(const Text, Prefix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Prefix)) and (Copy(Text, 1, Length(Prefix)) = Prefix);
end;

function TImportMap.IndexOf(const Scope, Key: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FEntries) do
    if (FEntries[Index].Scope = Scope) and (FEntries[Index].Key = Key) then
      Exit(Index);
  Result := -1;
end;

procedure TImportMap.BeginMap;
begin
  Inc(FMapCount);
end;

procedure TImportMap.AddIntegrity(const Key, Metadata: string; constref Base: TUrlRecord);
var
  Parsed: TUrlRecord;
  Url: string;
begin
  if not ParseUrlLike(Key, Base, Parsed) then
    Exit;
  Url := SerializeUrl(Parsed);
  if FIntegrity = nil then
  begin
    FIntegrity := TStringList.Create;
    FIntegrity.NameValueSeparator := #1;
    FIntegrity.CaseSensitive := True;
  end;
  if FIntegrity.IndexOfName(Url) < 0 then
    FIntegrity.Add(Url + #1 + Metadata);
end;

function TImportMap.IntegrityFor(const Url: string): string;
var
  Index: Integer;
begin
  Result := '';
  if FIntegrity = nil then
    Exit;
  Index := FIntegrity.IndexOfName(Url);
  if Index >= 0 then
    Result := FIntegrity.ValueFromIndex[Index];
end;

destructor TImportMap.Destroy;
begin
  FIntegrity.Free;
  FResolvedKeys.Free;
  inherited Destroy;
end;

procedure TImportMap.NoteResolved(const BaseUrl, Specifier: string);
var
  Index: Integer;
begin
  if FResolvedKeys = nil then
  begin
    FResolvedKeys := TStringList.Create;
    FResolvedKeys.Sorted := True;
    FResolvedKeys.CaseSensitive := True;
  end;
  if FResolvedKeys.Find(BaseUrl + #1 + Specifier, Index) then
    Exit;
  FResolvedKeys.Add(BaseUrl + #1 + Specifier);
  SetLength(FResolved, Length(FResolved) + 1);
  FResolved[High(FResolved)].BaseUrl := BaseUrl;
  FResolved[High(FResolved)].Specifier := Specifier;
end;

{ HTML's merge of a new import map: an entry whose key matches a
  specifier already resolved (exactly or as a "/" prefix) is dropped -
  for a scope, only resolutions from inside the scope count. }
function TImportMap.ChangesResolved(constref Entry: TImportMapEntry): Boolean;
var
  Index: Integer;
  Resolved: TResolvedModule;
begin
  for Index := 0 to High(FResolved) do
  begin
    Resolved := FResolved[Index];
    if (Entry.Scope <> '') and (Entry.Scope <> Resolved.BaseUrl) and
      not (EndsWithSlash(Entry.Scope) and StartsWith(Resolved.BaseUrl, Entry.Scope)) then
      Continue;
    if (Entry.Key = Resolved.Specifier) or (EndsWithSlash(Entry.Key) and StartsWith(Resolved.Specifier, Entry.Key)) then
      Exit(True);
  end;
  Result := False;
end;

procedure TImportMap.AddEntry(const Scope, Key, Value: string; ValueIsString: Boolean; constref Base: TUrlRecord;
  IsScope: Boolean);
var
  Parsed: TUrlRecord;
  Entry: TImportMapEntry;
  Existing: Integer;
begin
  if Key = '' then
    Exit;
  Entry.Scope := '';
  Entry.Map := FMapCount;
  { A scope key is a URL against the map's base ("" is the base itself). }
  if IsScope or (Scope <> '') then
  begin
    if not ParseUrl(Scope, Base, Parsed) then
      Exit;
    Entry.Scope := SerializeUrl(Parsed);
  end;
  if ParseUrlLike(Key, Base, Parsed) then
    Entry.Key := SerializeUrl(Parsed)
  else
    Entry.Key := Key;
  Entry.Address := '';
  if ValueIsString and ParseUrlLike(Value, Base, Parsed) then
    Entry.Address := SerializeUrl(Parsed);
  { A prefix key needs a prefix address. }
  if EndsWithSlash(Entry.Key) and not EndsWithSlash(Entry.Address) then
    Entry.Address := '';
  if ChangesResolved(Entry) then
    Exit;
  Existing := IndexOf(Entry.Scope, Entry.Key);
  if (Existing >= 0) and (FEntries[Existing].Map = Entry.Map) then
  begin
    FEntries[Existing] := Entry;
    Exit;
  end;
  if Existing >= 0 then
    Exit;
  SetLength(FEntries, Length(FEntries) + 1);
  FEntries[High(FEntries)] := Entry;
end;

function TImportMap.IsEmpty: Boolean;
begin
  Result := Length(FEntries) = 0;
end;

function TImportMap.MatchIn(const Scope, Normalized: string; Prefix: Boolean; out Url: string): TImportMapResult;
var
  Index, Best: Integer;
  Base, Target: TUrlRecord;
begin
  Url := '';
  Best := -1;
  for Index := 0 to High(FEntries) do
    if FEntries[Index].Scope = Scope then
    begin
      if FEntries[Index].Key = Normalized then
      begin
        Best := Index;
        Break;
      end;
      if Prefix and EndsWithSlash(FEntries[Index].Key) and StartsWith(Normalized, FEntries[Index].Key) and
        ((Best < 0) or (Length(FEntries[Index].Key) > Length(FEntries[Best].Key))) then
        Best := Index;
    end;
  if Best < 0 then
    Exit(ImportNoMatch);
  if FEntries[Best].Address = '' then
    Exit(ImportBlocked);
  if FEntries[Best].Key = Normalized then
  begin
    Url := FEntries[Best].Address;
    Exit(ImportResolved);
  end;
  { What follows the prefix, against the prefix's address (and still
    under it: "../" cannot climb out). }
  if not ParseUrl(FEntries[Best].Address, Base) or
    not ParseUrl(Copy(Normalized, Length(FEntries[Best].Key) + 1, MaxInt), Base, Target) then
    Exit(ImportBlocked);
  Url := SerializeUrl(Target);
  if not StartsWith(Url, FEntries[Best].Address) then
    Exit(ImportBlocked);
  Result := ImportResolved;
end;

function TImportMap.Resolve(const Specifier, Referrer: string; constref ReferrerBase: TUrlRecord;
  out Url: string): TImportMapResult;
var
  AsUrl: TUrlRecord;
  HasUrl: Boolean;
  Normalized, BestScope: string;
  Index: Integer;
  Prefix: Boolean;
  Tried: array of string;

  function Tested(const Scope: string): Boolean;
  var
    Item: Integer;
  begin
    for Item := 0 to High(Tried) do
      if Tried[Item] = Scope then
        Exit(True);
    Result := False;
  end;

begin
  Url := '';
  HasUrl := ParseUrlLike(Specifier, ReferrerBase, AsUrl);
  if HasUrl then
    Normalized := SerializeUrl(AsUrl)
  else
    Normalized := Specifier;
  Prefix := not HasUrl or IsSpecialScheme(AsUrl.Scheme);
  Result := ImportNoMatch;
  try
    { The scopes that cover the referrer, the most specific (longest) first. }
    Tried := nil;
    repeat
      BestScope := '';
      for Index := 0 to High(FEntries) do
        if (FEntries[Index].Scope <> '') and not Tested(FEntries[Index].Scope) and
          ((FEntries[Index].Scope = Referrer) or
           (EndsWithSlash(FEntries[Index].Scope) and StartsWith(Referrer, FEntries[Index].Scope))) and
          (Length(FEntries[Index].Scope) > Length(BestScope)) then
          BestScope := FEntries[Index].Scope;
      if BestScope = '' then
        Break;
      SetLength(Tried, Length(Tried) + 1);
      Tried[High(Tried)] := BestScope;
      Result := MatchIn(BestScope, Normalized, Prefix, Url);
      if Result <> ImportNoMatch then
        Exit;
    until False;
    Result := MatchIn('', Normalized, Prefix, Url);
    if Result <> ImportNoMatch then
      Exit;
    if HasUrl then
    begin
      Url := Normalized;
      Result := ImportResolved;
    end;
  finally
    { Only a resolution made goes into the resolved module set. }
    if Result = ImportResolved then
      NoteResolved(Referrer, Normalized);
  end;
end;

end.
