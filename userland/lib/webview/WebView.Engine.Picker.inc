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

{ WebView.Engine: the content blocker's element picker and zapper. While
  picking, the pointer belongs to the picker: the element under it is
  outlined (a user sheet naming it by its place in the document), a
  press picks it (OnElementPicked: it and its ancestors, its resource's
  address and its own selector) and the page never sees the pointer.
  Overlay sheets also preview a filter's selector and hide what a saved
  filter or the zapper took away, until the page is left. }

{ The element's place in its document: "html > body > div:nth-child(3)". }
function UniqueSelectorOf(Element: TElement): string;
var
  Current, Sibling: TElement;
  Position: Integer;
  Step: string;
begin
  Result := '';
  Current := Element;
  while Current <> nil do
  begin
    Position := 1;
    Sibling := Current.PreviousElementSibling;
    while Sibling <> nil do
    begin
      Inc(Position);
      Sibling := Sibling.PreviousElementSibling;
    end;
    Step := EscapeCssIdentifier(LowerCase(Current.LocalName));
    if Current.ParentElement <> nil then
      Step := Step + ':nth-child(' + IntToStr(Position) + ')';
    if Result = '' then
      Result := Step
    else
      Result := Step + ' > ' + Result;
    Current := Current.ParentElement;
  end;
end;

function NthOfTypeOf(Element: TElement): LongInt;
var
  Sibling: TElement;
begin
  Result := 1;
  Sibling := Element.PreviousElementSibling;
  while Sibling <> nil do
  begin
    if Sibling.LocalName = Element.LocalName then
      Inc(Result);
    Sibling := Sibling.PreviousElementSibling;
  end;
end;

function PickedElementOf(Element: TElement): TPickedElement;
const
  Names: array[0..5] of string = ('src', 'href', 'name', 'title', 'alt', 'type');
var
  Index: Integer;
  Value: string;
begin
  Result := Default(TPickedElement);
  Result.TagName := LowerCase(Element.LocalName);
  Result.Id := Element.Id;
  Value := Trim(Element.GetAttribute('class'));
  if Value <> '' then
    Result.Classes := Value.Split([' ', #9, #10, #13], TStringSplitOptions.ExcludeEmpty);
  for Index := Low(Names) to High(Names) do
  begin
    Value := Element.GetAttribute(Names[Index]);
    if Value = '' then
      Continue;
    SetLength(Result.Attributes, Length(Result.Attributes) + 1);
    Result.Attributes[High(Result.Attributes)].Name := Names[Index];
    Result.Attributes[High(Result.Attributes)].Value := Value;
  end;
  Result.NthOfType := NthOfTypeOf(Element);
end;

function TWebEngineView.ElementResourceUrl(Element: TElement): string;
var
  Source: TNavigable;
  Target: TUrlRecord;
  Value: string;
begin
  Result := '';
  Value := Trim(Element.GetAttribute('src'));
  if Value = '' then
    Value := Trim(Element.GetAttribute('data'));
  if Value = '' then
    Exit;
  Source := NavigableForNode(Element);
  if (Source <> nil) and (Source.Loader <> nil) and Source.Loader.ResolveUrl(Value, Target) then
    Result := SerializeUrl(Target);
end;

procedure TWebEngineView.SetPicking(Value: Boolean);
begin
  if FPicking = Value then
    Exit;
  FPicking := Value;
  FPickerHovered := '';
  if not Value then
    SetOverlayCss(OverlayHighlight, '');
end;

procedure TWebEngineView.SetOverlayCss(Slot: TOverlaySlot; const Css: string);
var
  Resources: TDocumentResources;
begin
  { The sheets of a document left behind stay with it (its resources do
    not free shared sheets, and it may come back from the history). }
  if FOverlayDocument <> FDocument then
  begin
    FOverlayDocument := FDocument;
    FillChar(FOverlaySheets, SizeOf(FOverlaySheets), 0);
    FHiddenSelectors := nil;
  end;
  if FDocument = nil then
    Exit;
  Resources := DocumentResourcesOf(FDocument);
  if Resources = nil then
    Exit;
  if FOverlaySheets[Slot] <> nil then
  begin
    Resources.RemoveUserStyleSheet(FOverlaySheets[Slot]);
    FreeAndNil(FOverlaySheets[Slot]);
  end;
  if Css <> '' then
  begin
    FOverlaySheets[Slot] := ParseStyleSheet(Css, coUser);
    Resources.AddUserStyleSheet(FOverlaySheets[Slot], True);
  end;
  RequestFrame;
end;

procedure TWebEngineView.ApplyHiddenSelectors;
var
  Css: string;
  Index: Integer;
begin
  Css := '';
  for Index := 0 to High(FHiddenSelectors) do
    Css := Css + FHiddenSelectors[Index] + ' { display: none !important; }'#10;
  SetOverlayCss(OverlayHidden, Css);
end;

procedure TWebEngineView.HideSelector(const Selector: string);
begin
  if Trim(Selector) = '' then
    Exit;
  { A list of another document is left behind with it. }
  if FOverlayDocument <> FDocument then
    SetOverlayCss(OverlayHidden, '');
  Insert(Selector, FHiddenSelectors, Length(FHiddenSelectors));
  ApplyHiddenSelectors;
end;

procedure TWebEngineView.UnhideLastSelector;
begin
  if (FOverlayDocument <> FDocument) or (Length(FHiddenSelectors) = 0) then
    Exit;
  SetLength(FHiddenSelectors, Length(FHiddenSelectors) - 1);
  ApplyHiddenSelectors;
end;

procedure TWebEngineView.PreviewSelector(const Selector: string);
begin
  if Trim(Selector) = '' then
    SetOverlayCss(OverlayPreview, '')
  else
    SetOverlayCss(OverlayPreview, Selector + ' { display: none !important; }');
end;

{ The pointer while picking: True when the picker took it. }
function TWebEngineView.PickerPointer(X, Y: LongInt; Pressed: Boolean): Boolean;
var
  Hit: THitTestResult;
  Path: TFramePath;
  Scale: Double;
  Element: TElement;
  Picked: TPickedPath;
  Selector: string;
begin
  Result := FPicking;
  if not Result or (FPainter = nil) then
    Exit;
  if FLayout.NeedsUpdate then
    UpdateLayout;
  Scale := DeviceScale;
  Hit := HitTestDeep(X / Scale, Y / Scale, Path);
  Element := Hit.Element;
  if Element = nil then
    Exit;
  Selector := UniqueSelectorOf(Element);
  if Selector <> FPickerHovered then
  begin
    FPickerHovered := Selector;
    SetOverlayCss(OverlayHighlight, Selector + ' { outline: 2px solid #e8384f !important; ' +
      'outline-offset: -2px !important; background-color: rgba(232, 56, 79, 0.25) !important; }');
  end;
  if not Pressed then
    Exit;
  Picked := nil;
  while (Element <> nil) and (Length(Picked) < 8) do
  begin
    if (LowerCase(Element.LocalName) = 'body') or (LowerCase(Element.LocalName) = 'html') then
      Break;
    SetLength(Picked, Length(Picked) + 1);
    Picked[High(Picked)] := PickedElementOf(Element);
    Element := Element.ParentElement;
  end;
  if Assigned(FOnElementPicked) then
    FOnElementPicked(Self, EncodePickedPath(Picked), ElementResourceUrl(Hit.Element), Selector);
end;
