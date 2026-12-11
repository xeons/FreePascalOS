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
  The document's name map, beside its id map: the connected embed, form,
  iframe, img and object elements (not in shadow trees) under each name
  the document is named by (HTML 3.1.6): their name attribute, and the
  id of an object, or of an img that also has a name. Kept up to date
  as elements connect, disconnect and change their id or name, so that
  document.foo and window.foo cost a lookup, not a walk.

  Window named access (HTML 7.2.2.3) answers from both maps: embed,
  form, img and object by name, and any element by id (the frames by
  name are the window's own properties).
}

function IsDocumentNamedKind(Element: TElement): Boolean;
var
  Atom: TAtom;
begin
  if not Element.IsHtml then
    Exit(False);
  Atom := Element.LocalNameAtom;
  Result := (Atom = AtomEmbed) or (Atom = AtomForm) or (Atom = AtomIframe) or (Atom = AtomImg) or
    (Atom = AtomObject);
end;

{ The names an element of a named kind is in the map under, given its
  id and name ('' for one it does not have); Second is '' when the two
  are the same. }
procedure DocumentNameKeys(Element: TElement; const IdValue, NameValue: string; out First, Second: string);
begin
  First := NameValue;
  Second := '';
  if IdValue = '' then
    Exit;
  if Element.IsHtmlElement(AtomObject) or (Element.IsHtmlElement(AtomImg) and (NameValue <> '')) then
    if IdValue <> NameValue then
      Second := IdValue;
end;

{ FNV-1a over the UTF-16 code units of Name (0 becomes 1). The
  multiplication wraps by design: no range or overflow checks (a build
  with -Cr raised ERangeError here, and the element's insertion steps
  stopped, so a named iframe got no navigable). }
{$push}{$R-}{$Q-}
function NameKeyHash(const Name: string): LongWord;
var
  Units: UnicodeString;
  Index: Integer;
begin
  Result := 2166136261;
  Units := UTF8Decode(Name);
  for Index := 1 to System.Length(Units) do
    Result := (Result xor Ord(Units[Index])) * 16777619;
  if Result = 0 then
    Result := 1;
end;
{$pop}

procedure NoteName(var Filter: array of QWord; const Name: string);
var
  Bit: LongWord;
begin
  if Name = '' then
    Exit;
  Bit := NameKeyHash(Name) and 4095;
  Filter[Bit shr 6] := Filter[Bit shr 6] or (QWord(1) shl (Bit and 63));
end;

function TDocument.MayHaveDocumentName(Hash: LongWord): Boolean;
var
  Bit: LongWord;
begin
  Bit := Hash and 4095;
  Result := (FNameFilter[Bit shr 6] and (QWord(1) shl (Bit and 63))) <> 0;
end;

procedure TDocument.RegisterDocumentNames(Element: TElement);
var
  First, Second: string;
begin
  DocumentNameKeys(Element, Element.AttributeValueOf(AtomId), Element.AttributeValueOf(AtomName), First, Second);
  TIdMap(FNameMap).Add(Element, First);
  TIdMap(FNameMap).Add(Element, Second);
  NoteName(FNameFilter, First);
  NoteName(FNameFilter, Second);
end;

procedure TDocument.UnregisterDocumentNames(Element: TElement);
var
  First, Second: string;
begin
  DocumentNameKeys(Element, Element.AttributeValueOf(AtomId), Element.AttributeValueOf(AtomName), First, Second);
  TIdMap(FNameMap).Remove(Element, First);
  TIdMap(FNameMap).Remove(Element, Second);
end;

{ The id or name of a connected element of a named kind changed: out
  under the names it had, in under the names it has. }
procedure TDocument.DocumentNamesChanged(Element: TElement; LocalAtom: TAtom; const OldValue: string;
  HadValue: Boolean);
var
  OldId, OldName, First, Second: string;
begin
  OldId := Element.AttributeValueOf(AtomId);
  OldName := Element.AttributeValueOf(AtomName);
  if not HadValue then
  begin
    if LocalAtom = AtomId then
      OldId := ''
    else
      OldName := '';
  end
  else if LocalAtom = AtomId then
    OldId := OldValue
  else
    OldName := OldValue;
  DocumentNameKeys(Element, OldId, OldName, First, Second);
  TIdMap(FNameMap).Remove(Element, First);
  TIdMap(FNameMap).Remove(Element, Second);
  RegisterDocumentNames(Element);
end;

{ Adds Element to Found (at most two kept) unless it is there. }
procedure AddDistinct(var Found: array of TElement; var Count: Integer; Element: TElement);
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if Found[Index] = Element then
      Exit;
  if Count < 2 then
    Found[Count] := Element;
  Inc(Count);
end;

function TDocument.DocumentNamedElement(const Name: string; out Single: TElement): Integer;
var
  Entry: TIdEntry;
  Found: array[0..1] of TElement;
  Index, Count: Integer;
begin
  Single := nil;
  if Name = '' then
    Exit(0);
  Entry := TIdMap(FNameMap).Find(Name);
  if Entry = nil then
    Exit(0);
  Count := 0;
  for Index := 0 to Entry.Count - 1 do
  begin
    AddDistinct(Found, Count, Entry.Elements[Index]);
    if Count > 1 then
      Exit(2);
  end;
  if Count = 1 then
    Single := Found[0];
  Result := Count;
end;

function TDocument.WindowNamedElement(const Name: string; out Single: TElement): Integer;
var
  Entry: TIdEntry;
  Found: array[0..1] of TElement;
  Index, Count: Integer;
  Element: TElement;
begin
  Single := nil;
  if Name = '' then
    Exit(0);
  Count := 0;
  Entry := TIdMap(FIdMap).Find(Name);
  if Entry <> nil then
    for Index := 0 to Entry.Count - 1 do
    begin
      AddDistinct(Found, Count, Entry.Elements[Index]);
      if Count > 1 then
        Exit(2);
    end;
  Entry := TIdMap(FNameMap).Find(Name);
  if Entry <> nil then
    for Index := 0 to Entry.Count - 1 do
    begin
      Element := Entry.Elements[Index];
      { An iframe's name is its navigable's (a window property of its
        own); the map's ids are in the id map. }
      if Element.IsHtmlElement(AtomIframe) or (Element.AttributeValueOf(AtomName) <> Name) then
        Continue;
      AddDistinct(Found, Count, Element);
      if Count > 1 then
        Exit(2);
    end;
  if Count = 1 then
    Single := Found[0];
  Result := Count;
end;

function IsDocumentNamedElement(Element: TElement; const Name: string): Boolean;
var
  First, Second: string;
begin
  Result := False;
  if (Name = '') or not IsDocumentNamedKind(Element) then
    Exit;
  DocumentNameKeys(Element, Element.AttributeValueOf(AtomId), Element.AttributeValueOf(AtomName), First, Second);
  Result := (First = Name) or (Second = Name);
end;

function IsWindowNamedElement(Element: TElement; const Name: string): Boolean;
begin
  if Name = '' then
    Exit(False);
  if Element.AttributeValueOf(AtomId) = Name then
    Exit(True);
  Result := IsDocumentNamedKind(Element) and not Element.IsHtmlElement(AtomIframe) and
    (Element.AttributeValueOf(AtomName) = Name);
end;

function TDocument.DocumentNames: TStringArray;
var
  Node: TNode;
  First, Second: string;
  Count: Integer;

  procedure AddName(const Name: string);
  var
    Index: Integer;
  begin
    if Name = '' then
      Exit;
    for Index := 0 to Count - 1 do
      if Result[Index] = Name then
        Exit;
    if Count >= System.Length(Result) then
      SetLength(Result, Count * 2 + 8);
    Result[Count] := Name;
    Inc(Count);
  end;

begin
  Result := nil;
  Count := 0;
  Node := GetFirstChild;
  while Node <> nil do
  begin
    if (Node.FNodeType = NodeTypeElement) and IsDocumentNamedKind(TElement(Node)) then
    begin
      DocumentNameKeys(TElement(Node), TElement(Node).AttributeValueOf(AtomId),
        TElement(Node).AttributeValueOf(AtomName), First, Second);
      AddName(First);
      AddName(Second);
    end;
    Node := Node.NextInTree(Self);
  end;
  SetLength(Result, Count);
end;
