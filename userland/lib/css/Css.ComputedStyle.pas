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
  A computed style: one pointer per property group to a shared style
  struct, the custom properties, and helpers to read values the way
  layout and painting want them.

  Styles are immutable and reference counted. Many elements hold the
  same style object (the style sharing cache), and different styles
  share structs.
}
unit Css.ComputedStyle;

{$mode objfpc}
{$H+}

interface

uses
  Css.Atoms, Css.Keywords, Css.Colors, Css.Values, Css.Selectors, Css.PropertyIds, Css.ComputedValues,
  Css.StyleStructs, Css.CustomProperties;

type
  TCssComputedStyle = class
  private
    FReferences: LongInt;
  public
    Structs: array[TCssStructGroup] of PCssStyleStruct;
    Custom: TCssCustomProperties;
    PseudoElement: TCssPseudoElement;
    { A number unique to this style (hash keys). }
    Serial: LongWord;
    { When the font size comes from a font-size keyword (medium, small...),
      maybe scaled by em or percentages: the size as a multiple of the
      family's medium size (16px, 13px for monospace), so that a change of
      family changes the size as in browsers; 0 otherwise. }
    FontSizeKeywordFactor: Double;
    { Its children are flex or grid items (it is a flex or grid
      container, or display: contents inside one): their display is
      blockified. }
    BlockifiesChildren: Boolean;
    constructor Create;
    destructor Destroy; override;
    function AddRef: TCssComputedStyle;
    procedure Release;
    { A copy sharing its value groups with this style (a new reference):
      for a style the layout derives from an element's (an anchored
      box's resolved insets), changed with SetValue. }
    function Derive: TCssComputedStyle;
    { Replaces a longhand's computed value (its group is copied first);
      takes a reference to the value's data. }
    procedure SetValue(Id: TCssPropertyId; const NewValue: TCssComputedValue);
    { The computed value of a physical longhand. }
    function Value(Id: TCssPropertyId): PCssComputedValue;
    function Keyword(Id: TCssPropertyId): TCssKeyword;
    { A length-percentage resolved against Basis (px). }
    function Length(Id: TCssPropertyId; Basis: Double = 0): Double;
    function FontSize: Double;
    { The color property. }
    function Color: TCssColor;
    { A color property with currentcolor resolved. }
    function ColorOf(Id: TCssPropertyId): TCssColor;
    function CustomProperty(const Name: string): string;
    { CSSOM-style text of a computed value. }
    function SerializeProperty(Id: TCssPropertyId): string;
    { Whether display is none. }
    function IsDisplayNone: Boolean;
    { white-space as one of its legacy keywords (normal, pre, nowrap,
      pre-wrap, pre-line, break-spaces) from white-space-collapse and
      text-wrap-mode; the pairs no keyword says are given as the nearest
      (preserved breaks without wrapping as nowrap, preserved spaces as
      pre-wrap or pre). }
    function WhiteSpace: TCssKeyword;
    property References: LongInt read FReferences;
  end;

var
  LiveStyleCount: Integer = 0;
  NextStyleSerial: LongWord = 0;

implementation

uses
  Css.Tokens, Css.Properties, Css.Serialization, Css.Shorthands, Css.ShorthandSerialization, Css.ResolvedValues;

constructor TCssComputedStyle.Create;
begin
  inherited Create;
  FReferences := 1;
  Serial := InterlockedIncrement(NextStyleSerial);
  InterlockedIncrement(LiveStyleCount);
end;

destructor TCssComputedStyle.Destroy;
var
  Group: TCssStructGroup;
begin
  for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
    ReleaseStruct(Structs[Group]);
  Custom.Release;
  InterlockedDecrement(LiveStyleCount);
  inherited Destroy;
end;

function TCssComputedStyle.AddRef: TCssComputedStyle;
begin
  if Self <> nil then
    InterlockedIncrement(FReferences);
  Result := Self;
end;

procedure TCssComputedStyle.Release;
begin
  if Self = nil then
    Exit;
  if InterlockedDecrement(FReferences) = 0 then
    Free;
end;

function TCssComputedStyle.Derive: TCssComputedStyle;
var
  Group: TCssStructGroup;
begin
  Result := TCssComputedStyle.Create;
  for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
  begin
    Result.Structs[Group] := Structs[Group];
    AddRefStruct(Structs[Group]);
  end;
  Result.Custom := Custom.AddRef;
  Result.PseudoElement := PseudoElement;
  Result.FontSizeKeywordFactor := FontSizeKeywordFactor;
  Result.BlockifiesChildren := BlockifiesChildren;
end;

procedure TCssComputedStyle.SetValue(Id: TCssPropertyId; const NewValue: TCssComputedValue);
var
  Group: TCssStructGroup;
  Copy: PCssStyleStruct;
  Slot: PCssComputedValue;
begin
  { Always a copy: a group may be shared through the struct cache. }
  Group := PropertyGroup(Id);
  Copy := CopyStruct(Structs[Group]);
  ReleaseStruct(Structs[Group]);
  Structs[Group] := Copy;
  Slot := StructValue(Structs[Group], PropertySlot(Id));
  AddRefComputed(NewValue);
  ReleaseComputed(Slot^);
  Slot^ := NewValue;
end;

function TCssComputedStyle.Value(Id: TCssPropertyId): PCssComputedValue;
begin
  Result := StructValue(Structs[PropertyGroup(Id)], PropertySlot(Id));
end;

function TCssComputedStyle.Keyword(Id: TCssPropertyId): TCssKeyword;
begin
  Result := KeywordOfComputed(Value(Id)^);
end;

function TCssComputedStyle.Length(Id: TCssPropertyId; Basis: Double): Double;
begin
  Result := ResolveComputed(Value(Id)^, Basis);
end;

function TCssComputedStyle.FontSize: Double;
begin
  Result := Value(cpFontSize)^.Number;
end;

function TCssComputedStyle.Color: TCssColor;
begin
  Result := ComputedToColor(Value(cpColor)^, TransparentColor);
end;

function TCssComputedStyle.ColorOf(Id: TCssPropertyId): TCssColor;
begin
  Result := ComputedToColor(Value(Id)^, Color);
end;

function TCssComputedStyle.CustomProperty(const Name: string): string;
var
  Tokens: TCssTokenArray;
begin
  Result := '';
  if Custom.Find(FindAtom(Name), Tokens) then
    Result := SerializeTokenArray(Tokens);
end;

{ A logical longhand's physical one in this style's writing mode and
  direction. }
function PhysicalOf(Style: TCssComputedStyle; Id: TCssPropertyId): TCssPropertyId;
var
  Mode: TCssWritingMode;
begin
  case Style.Keyword(cpWritingMode) of
    kwVerticalRl: Mode := wmVerticalRl;
    kwVerticalLr: Mode := wmVerticalLr;
    kwSidewaysRl: Mode := wmSidewaysRl;
    kwSidewaysLr: Mode := wmSidewaysLr;
  else
    Mode := wmHorizontalTb;
  end;
  Result := PhysicalProperty(Id, Mode, Style.Keyword(cpDirection) = kwRtl);
end;

{ CSSOM: a shorthand's computed value from its longhands' (Css.ShorthandSerialization). }
function SerializeShorthand(Style: TCssComputedStyle; Id: TCssPropertyId): string;
var
  Longhands: TCssPropertyIdArray;
  Parts: array of string;
  Index: Integer;
begin
  Result := '';
  Longhands := ShorthandLonghands(Id);
  if System.Length(Longhands) = 0 then
    Exit;
  SetLength(Parts, System.Length(Longhands));
  for Index := 0 to High(Longhands) do
    { text-decoration leaves its color out when it is currentcolor. }
    if (Longhands[Index] = cpTextDecorationColor) and (Style.Value(cpTextDecorationColor)^.Kind = cvCurrentColor) then
      Parts[Index] := 'currentcolor'
    else
      Parts[Index] := Style.SerializeProperty(Longhands[Index]);
  Result := SerializeShorthandParts(Id, Parts);
end;

function TCssComputedStyle.SerializeProperty(Id: TCssPropertyId): string;
begin
  if (Id <= cpInvalid) or (Id >= cpCustom) then
    Exit('');
  if IsShorthand(Id) then
    Exit(SerializeShorthand(Self, Id));
  if IsLogical(Id) then
    Id := PhysicalOf(Self, Id);
  { getComputedStyle's resolved value where it is not the computed one. }
  Result := ResolvedText(Id, Value(Id)^, Color, FontSize);
  if Result = '' then
    Result := SerializeComputed(Value(Id)^);
end;

function TCssComputedStyle.IsDisplayNone: Boolean;
begin
  Result := Keyword(cpDisplay) = kwNone;
end;

function TCssComputedStyle.WhiteSpace: TCssKeyword;
var
  Collapse, Mode: TCssKeyword;
begin
  Collapse := Keyword(cpWhiteSpaceCollapse);
  Mode := Keyword(cpTextWrapMode);
  Result := LegacyWhiteSpace(Collapse, Mode);
  if Result <> kwInvalid then
    Exit;
  if Collapse = kwPreserveBreaks then
    Result := kwNowrap
  else if Mode = kwNowrap then
    Result := kwPre
  else
    Result := kwPreWrap;
end;

end.
