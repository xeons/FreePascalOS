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

  The candidates follow uBlock Origin's element picker
  (https://github.com/gorhill/uBlock, src/js/scriptlets/epicker.js),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3.
}

{
  The filters the element picker offers for what was picked, as uBO's
  picker does:

  - cosmetic candidates, from the element out to its ancestors: its id
    ("#banner"), its classes (".ad.box"), or its tag with an identifying
    attribute (img[src="..."], a[href="..."]); a broader candidate joins
    the parent's to the element's with " > " (more specific to the page,
    less likely to hide something else);
  - network candidates for the element's resource (an image's or a
    frame's address): the whole address without its scheme, then
    shorter paths, then the host ("||ads.example.com^").

  A cosmetic filter is specific to the site ("example.com##.ad") or
  generic ("##.ad"), as the user chooses.
}
unit ContentBlocking.PickerFilters;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TPickedAttribute = record
    Name, Value: string;
  end;

  TPickedElement = record
    TagName: string;
    Id: string;
    Classes: TStringArray;
    Attributes: array of TPickedAttribute;
    { Its place among its siblings of the same tag (1 first; 0 unknown). }
    NthOfType: LongInt;
  end;

  { The picked element first, then its ancestors up to the body. }
  TPickedPath = array of TPickedElement;

{ The element's own selector (id, classes, or tag and attribute). }
function ElementSelector(constref Element: TPickedElement): string;
{ Cosmetic candidates, most specific to the element first. }
function CosmeticCandidates(const Path: TPickedPath; MaximumDepth: Integer = 4): TStringArray;
{ Network candidates for a resource's address, longest first. }
function NetworkCandidates(const Url: string): TStringArray;
{ "example.com##.ad", or "##.ad" when Generic. }
function CosmeticFilterFor(const Hostname, Selector: string; Generic: Boolean): string;
{ A CSS identifier escaped for a selector. }
function EscapeCssIdentifier(const Name: string): string;
{ A CSS string in double quotes. }
function QuoteCssString(const Value: string): string;
{ Path as text (a line an element: tag, id, classes, attributes), for
  the content process to tell the browser; and back. }
function EncodePickedPath(const Path: TPickedPath): string;
function DecodePickedPath(const Text: string): TPickedPath;

implementation

const
  { Attributes that say what an element is, in uBO's order. }
  IdentifyingAttributes: array[0..5] of string = ('src', 'href', 'name', 'title', 'alt', 'type');

function EscapeCssIdentifier(const Name: string): string;
var
  Index: Integer;
  Character: Char;
begin
  Result := '';
  for Index := 1 to Length(Name) do
  begin
    Character := Name[Index];
    if (Character in ['a'..'z', 'A'..'Z', '_', '-']) or (Ord(Character) >= 128) or
       ((Character in ['0'..'9']) and (Index > 1)) then
      Result := Result + Character
    else if Character in ['0'..'9'] then
      Result := Result + '\3' + Character + ' '
    else
      Result := Result + '\' + Character;
  end;
end;

function QuoteCssString(const Value: string): string;
begin
  Result := '"' + StringReplace(StringReplace(Value, '\', '\\', [rfReplaceAll]), '"', '\"', [rfReplaceAll]) + '"';
end;

function AttributeValue(constref Element: TPickedElement; const Name: string; out Value: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Element.Attributes) do
    if Element.Attributes[Index].Name = Name then
    begin
      Value := Element.Attributes[Index].Value;
      Exit(Value <> '');
    end;
  Value := '';
  Result := False;
end;

function ElementSelector(constref Element: TPickedElement): string;
var
  Index: Integer;
  Value: string;
begin
  if Element.Id <> '' then
    Exit('#' + EscapeCssIdentifier(Element.Id));
  if Length(Element.Classes) > 0 then
  begin
    Result := '';
    for Index := 0 to High(Element.Classes) do
      if Element.Classes[Index] <> '' then
        Result := Result + '.' + EscapeCssIdentifier(Element.Classes[Index]);
    if Result <> '' then
      Exit;
  end;
  Result := LowerCase(Element.TagName);
  for Index := Low(IdentifyingAttributes) to High(IdentifyingAttributes) do
    if AttributeValue(Element, IdentifyingAttributes[Index], Value) then
    begin
      { Long addresses: their start is enough (uBO cuts at 128). }
      if Length(Value) > 128 then
        Exit(Result + '[' + IdentifyingAttributes[Index] + '^=' + QuoteCssString(Copy(Value, 1, 128)) + ']');
      Exit(Result + '[' + IdentifyingAttributes[Index] + '=' + QuoteCssString(Value) + ']');
    end;
  if Element.NthOfType > 0 then
    Result := Result + ':nth-of-type(' + IntToStr(Element.NthOfType) + ')';
end;

procedure AddUnique(var List: TStringArray; const Value: string);
var
  Index: Integer;
begin
  if Value = '' then
    Exit;
  for Index := 0 to High(List) do
    if List[Index] = Value then
      Exit;
  SetLength(List, Length(List) + 1);
  List[High(List)] := Value;
end;

function CosmeticCandidates(const Path: TPickedPath; MaximumDepth: Integer): TStringArray;
var
  Depth: Integer;
  Own, Joined: string;
begin
  Result := nil;
  if Length(Path) = 0 then
    Exit;
  Own := ElementSelector(Path[0]);
  AddUnique(Result, Own);
  { The tag with the classes or id, a little more specific. }
  if (Path[0].Id <> '') or (Length(Path[0].Classes) > 0) then
    AddUnique(Result, LowerCase(Path[0].TagName) + Own);
  Joined := Own;
  Depth := 1;
  while (Depth <= High(Path)) and (Depth < MaximumDepth) do
  begin
    Joined := ElementSelector(Path[Depth]) + ' > ' + Joined;
    AddUnique(Result, Joined);
    Inc(Depth);
  end;
end;

function NetworkCandidates(const Url: string): TStringArray;
var
  Rest, Host, Path: string;
  SchemeEnd, Slash, Cut: Integer;
begin
  Result := nil;
  SchemeEnd := Pos('://', Url);
  if SchemeEnd = 0 then
    Exit;
  Rest := Copy(Url, SchemeEnd + 3, Length(Url));
  Cut := Pos('#', Rest);
  if Cut > 0 then
    Rest := Copy(Rest, 1, Cut - 1);
  Slash := Pos('/', Rest);
  if Slash = 0 then
  begin
    Host := Rest;
    Path := '';
  end
  else
  begin
    Host := Copy(Rest, 1, Slash - 1);
    Path := Copy(Rest, Slash, Length(Rest));
  end;
  if Host = '' then
    Exit;
  if Path <> '' then
  begin
    AddUnique(Result, '||' + Host + Path);
    Cut := Pos('?', Path);
    if Cut > 0 then
    begin
      Path := Copy(Path, 1, Cut - 1);
      AddUnique(Result, '||' + Host + Path);
    end;
    { Each shorter directory. }
    while Length(Path) > 1 do
    begin
      if Path[Length(Path)] = '/' then
        Delete(Path, Length(Path), 1);
      Cut := LastDelimiter('/', Path);
      if Cut <= 1 then
        Break;
      Path := Copy(Path, 1, Cut);
      AddUnique(Result, '||' + Host + Path);
    end;
  end;
  AddUnique(Result, '||' + Host + '^');
end;

function CosmeticFilterFor(const Hostname, Selector: string; Generic: Boolean): string;
begin
  if Generic or (Hostname = '') then
    Result := '##' + Selector
  else
    Result := Hostname + '##' + Selector;
end;

function Clean(const Text: string): string;
begin
  Result := StringReplace(StringReplace(StringReplace(Text, #9, ' ', [rfReplaceAll]), #10, ' ', [rfReplaceAll]),
    #13, ' ', [rfReplaceAll]);
end;

function EncodePickedPath(const Path: TPickedPath): string;
var
  Index, Item: Integer;
  Line: string;
begin
  Result := '';
  for Index := 0 to High(Path) do
  begin
    Line := Clean(Path[Index].TagName) + #9 + Clean(Path[Index].Id) + #9 + IntToStr(Path[Index].NthOfType) + #9;
    for Item := 0 to High(Path[Index].Classes) do
    begin
      if Item > 0 then
        Line := Line + ' ';
      Line := Line + Clean(Path[Index].Classes[Item]);
    end;
    for Item := 0 to High(Path[Index].Attributes) do
      Line := Line + #9 + Clean(Path[Index].Attributes[Item].Name) + '=' + Clean(Path[Index].Attributes[Item].Value);
    Result := Result + Line + #10;
  end;
end;

function DecodePickedPath(const Text: string): TPickedPath;
var
  Lines, Fields: TStringArray;
  Index, Item, Equals: Integer;
  Element: TPickedElement;
begin
  Result := nil;
  Lines := Text.Split([#10]);
  for Index := 0 to High(Lines) do
  begin
    Fields := Lines[Index].Split([#9]);
    if Length(Fields) < 4 then
      Continue;
    Element := Default(TPickedElement);
    Element.TagName := Fields[0];
    Element.Id := Fields[1];
    Element.NthOfType := StrToIntDef(Fields[2], 0);
    if Trim(Fields[3]) <> '' then
      Element.Classes := Trim(Fields[3]).Split([' '], TStringSplitOptions.ExcludeEmpty);
    for Item := 4 to High(Fields) do
    begin
      Equals := Pos('=', Fields[Item]);
      if Equals = 0 then
        Continue;
      SetLength(Element.Attributes, Length(Element.Attributes) + 1);
      Element.Attributes[High(Element.Attributes)].Name := Copy(Fields[Item], 1, Equals - 1);
      Element.Attributes[High(Element.Attributes)].Value := Copy(Fields[Item], Equals + 1, Length(Fields[Item]));
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Element;
  end;
end;

end.
