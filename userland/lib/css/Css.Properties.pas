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
  Looking properties up: names (with the legacy aliases), table rows,
  where each longhand's computed value lives (its group and slot), and
  the logical properties' mapping to physical ones.
}
unit Css.Properties;

{$mode objfpc}
{$H+}

interface

uses
  Css.PropertyIds;

type
  TCssWritingMode = (wmHorizontalTb, wmVerticalRl, wmVerticalLr, wmSidewaysRl, wmSidewaysLr);

  { The four sides in logical terms. }
  TCssLogicalSide = (lsBlockStart, lsBlockEnd, lsInlineStart, lsInlineEnd);
  TCssPhysicalSide = (psTop, psRight, psBottom, psLeft);

function PropertyName(Id: TCssPropertyId): string;
{ The property a (case-insensitive) name stands for; cpCustom for
  "--name", cpInvalid for unknown names. }
function PropertyByName(const Name: string): TCssPropertyId;
{ The supported property names (CSSOM's "supported CSS properties"):
  every property's name, then the legacy and vendor-prefixed aliases,
  all lower case; not custom properties. }
function SupportedPropertyNameCount: Integer;
function SupportedPropertyName(Index: Integer): string;
function PropertyInfo(Id: TCssPropertyId): TCssPropertyInfo;
function PropertyGroup(Id: TCssPropertyId): TCssPropertyGroup;
function IsInheritedProperty(Id: TCssPropertyId): Boolean;
{ A longhand's slot within its group's struct. }
function PropertySlot(Id: TCssPropertyId): Integer;
{ The number of properties stored in a group. }
function GroupSize(Group: TCssPropertyGroup): Integer;
{ The property stored in a group's slot. }
function PropertyAtSlot(Group: TCssPropertyGroup; Slot: Integer): TCssPropertyId;
function IsCustomPropertyName(const Name: string): Boolean;

{ The physical side a logical side is in a writing mode and direction. }
function PhysicalSide(Side: TCssLogicalSide; WritingMode: TCssWritingMode; RightToLeft: Boolean): TCssPhysicalSide;
{ The physical property a logical longhand stands for. }
function PhysicalProperty(Id: TCssPropertyId; WritingMode: TCssWritingMode; RightToLeft: Boolean): TCssPropertyId;

implementation

uses
  TypInfo, Css.Atoms, Css.PropertyTable;

var
  Names: array[TCssPropertyId] of string;
  SortedNames: array of string;
  SortedIds: array of TCssPropertyId;
  Slots: array[TCssPropertyId] of Integer;
  GroupSizes: array[TCssPropertyGroup] of Integer;
  SlotProperties: array[TCssPropertyGroup] of array of TCssPropertyId;

function KebabName(const Identifier: string): string;
var
  Index: Integer;
  Character: Char;
begin
  Result := '';
  for Index := 3 to Length(Identifier) do
  begin
    Character := Identifier[Index];
    if Character in ['A'..'Z'] then
    begin
      if Result <> '' then
        Result := Result + '-';
      Result := Result + Chr(Ord(Character) + 32);
    end
    else
      Result := Result + Character;
  end;
end;

function PropertyName(Id: TCssPropertyId): string;
begin
  Result := Names[Id];
end;

function IsCustomPropertyName(const Name: string): Boolean;
begin
  Result := (Length(Name) > 2) and (Name[1] = '-') and (Name[2] = '-');
end;

type
  TPropertyAlias = record
    Alias, Target: string;
  end;

const
  { Legacy names and vendor prefixed spellings that are the same property
    (CSS Cascade's legacy name aliases, the -webkit- and -moz- ones browsers
    keep), sorted by alias. }
  PropertyAliases: array[0..101] of TPropertyAlias = (
    (Alias: '-moz-animation'; Target: 'animation'),
    (Alias: '-moz-animation-delay'; Target: 'animation-delay'),
    (Alias: '-moz-animation-direction'; Target: 'animation-direction'),
    (Alias: '-moz-animation-duration'; Target: 'animation-duration'),
    (Alias: '-moz-animation-fill-mode'; Target: 'animation-fill-mode'),
    (Alias: '-moz-animation-iteration-count'; Target: 'animation-iteration-count'),
    (Alias: '-moz-animation-name'; Target: 'animation-name'),
    (Alias: '-moz-animation-play-state'; Target: 'animation-play-state'),
    (Alias: '-moz-animation-timing-function'; Target: 'animation-timing-function'),
    (Alias: '-moz-backface-visibility'; Target: 'backface-visibility'),
    (Alias: '-moz-border-end'; Target: 'border-inline-end'),
    (Alias: '-moz-border-end-color'; Target: 'border-inline-end-color'),
    (Alias: '-moz-border-end-style'; Target: 'border-inline-end-style'),
    (Alias: '-moz-border-end-width'; Target: 'border-inline-end-width'),
    (Alias: '-moz-border-image'; Target: 'border-image'),
    (Alias: '-moz-border-start'; Target: 'border-inline-start'),
    (Alias: '-moz-border-start-color'; Target: 'border-inline-start-color'),
    (Alias: '-moz-border-start-style'; Target: 'border-inline-start-style'),
    (Alias: '-moz-border-start-width'; Target: 'border-inline-start-width'),
    (Alias: '-moz-box-sizing'; Target: 'box-sizing'),
    (Alias: '-moz-font-feature-settings'; Target: 'font-feature-settings'),
    (Alias: '-moz-hyphens'; Target: 'hyphens'),
    (Alias: '-moz-margin-end'; Target: 'margin-inline-end'),
    (Alias: '-moz-margin-start'; Target: 'margin-inline-start'),
    (Alias: '-moz-padding-end'; Target: 'padding-inline-end'),
    (Alias: '-moz-padding-start'; Target: 'padding-inline-start'),
    (Alias: '-moz-perspective'; Target: 'perspective'),
    (Alias: '-moz-perspective-origin'; Target: 'perspective-origin'),
    (Alias: '-moz-tab-size'; Target: 'tab-size'),
    (Alias: '-moz-transform'; Target: 'transform'),
    (Alias: '-moz-transform-origin'; Target: 'transform-origin'),
    (Alias: '-moz-transform-style'; Target: 'transform-style'),
    (Alias: '-moz-transition'; Target: 'transition'),
    (Alias: '-moz-transition-delay'; Target: 'transition-delay'),
    (Alias: '-moz-transition-duration'; Target: 'transition-duration'),
    (Alias: '-moz-transition-property'; Target: 'transition-property'),
    (Alias: '-moz-transition-timing-function'; Target: 'transition-timing-function'),
    (Alias: '-moz-user-select'; Target: 'user-select'),
    (Alias: '-webkit-align-content'; Target: 'align-content'),
    (Alias: '-webkit-align-items'; Target: 'align-items'),
    (Alias: '-webkit-align-self'; Target: 'align-self'),
    (Alias: '-webkit-animation'; Target: 'animation'),
    (Alias: '-webkit-animation-delay'; Target: 'animation-delay'),
    (Alias: '-webkit-animation-direction'; Target: 'animation-direction'),
    (Alias: '-webkit-animation-duration'; Target: 'animation-duration'),
    (Alias: '-webkit-animation-fill-mode'; Target: 'animation-fill-mode'),
    (Alias: '-webkit-animation-iteration-count'; Target: 'animation-iteration-count'),
    (Alias: '-webkit-animation-name'; Target: 'animation-name'),
    (Alias: '-webkit-animation-play-state'; Target: 'animation-play-state'),
    (Alias: '-webkit-animation-timing-function'; Target: 'animation-timing-function'),
    (Alias: '-webkit-appearance'; Target: 'appearance'),
    (Alias: '-webkit-backdrop-filter'; Target: 'backdrop-filter'),
    (Alias: '-webkit-backface-visibility'; Target: 'backface-visibility'),
    (Alias: '-webkit-background-clip'; Target: 'background-clip'),
    (Alias: '-webkit-background-origin'; Target: 'background-origin'),
    (Alias: '-webkit-background-size'; Target: 'background-size'),
    (Alias: '-webkit-border-bottom-left-radius'; Target: 'border-bottom-left-radius'),
    (Alias: '-webkit-border-bottom-right-radius'; Target: 'border-bottom-right-radius'),
    (Alias: '-webkit-border-image'; Target: 'border-image'),
    (Alias: '-webkit-border-radius'; Target: 'border-radius'),
    (Alias: '-webkit-border-top-left-radius'; Target: 'border-top-left-radius'),
    (Alias: '-webkit-border-top-right-radius'; Target: 'border-top-right-radius'),
    (Alias: '-webkit-box-shadow'; Target: 'box-shadow'),
    (Alias: '-webkit-box-sizing'; Target: 'box-sizing'),
    (Alias: '-webkit-clip-path'; Target: 'clip-path'),
    (Alias: '-webkit-filter'; Target: 'filter'),
    (Alias: '-webkit-flex'; Target: 'flex'),
    (Alias: '-webkit-flex-basis'; Target: 'flex-basis'),
    (Alias: '-webkit-flex-direction'; Target: 'flex-direction'),
    (Alias: '-webkit-flex-flow'; Target: 'flex-flow'),
    (Alias: '-webkit-flex-grow'; Target: 'flex-grow'),
    (Alias: '-webkit-flex-shrink'; Target: 'flex-shrink'),
    (Alias: '-webkit-flex-wrap'; Target: 'flex-wrap'),
    (Alias: '-webkit-font-feature-settings'; Target: 'font-feature-settings'),
    (Alias: '-webkit-justify-content'; Target: 'justify-content'),
    (Alias: '-webkit-mask'; Target: 'mask'),
    (Alias: '-webkit-mask-clip'; Target: 'mask-clip'),
    (Alias: '-webkit-mask-composite'; Target: 'mask-composite'),
    (Alias: '-webkit-mask-image'; Target: 'mask-image'),
    (Alias: '-webkit-mask-origin'; Target: 'mask-origin'),
    (Alias: '-webkit-mask-position'; Target: 'mask-position'),
    (Alias: '-webkit-mask-position-x'; Target: 'mask-position-x'),
    (Alias: '-webkit-mask-position-y'; Target: 'mask-position-y'),
    (Alias: '-webkit-mask-repeat'; Target: 'mask-repeat'),
    (Alias: '-webkit-mask-size'; Target: 'mask-size'),
    (Alias: '-webkit-order'; Target: 'order'),
    (Alias: '-webkit-perspective'; Target: 'perspective'),
    (Alias: '-webkit-perspective-origin'; Target: 'perspective-origin'),
    (Alias: '-webkit-transform'; Target: 'transform'),
    (Alias: '-webkit-transform-origin'; Target: 'transform-origin'),
    (Alias: '-webkit-transform-style'; Target: 'transform-style'),
    (Alias: '-webkit-transition'; Target: 'transition'),
    (Alias: '-webkit-transition-delay'; Target: 'transition-delay'),
    (Alias: '-webkit-transition-duration'; Target: 'transition-duration'),
    (Alias: '-webkit-transition-property'; Target: 'transition-property'),
    (Alias: '-webkit-transition-timing-function'; Target: 'transition-timing-function'),
    (Alias: '-webkit-user-select'; Target: 'user-select'),
    (Alias: 'font-width'; Target: 'font-stretch'),
    (Alias: 'grid-column-gap'; Target: 'column-gap'),
    (Alias: 'grid-gap'; Target: 'gap'),
    (Alias: 'grid-row-gap'; Target: 'row-gap'),
    (Alias: 'word-wrap'; Target: 'overflow-wrap'));

function SupportedPropertyNameCount: Integer;
begin
  Result := Ord(cpCustom) - Ord(cpInvalid) - 1 + Length(PropertyAliases);
end;

function SupportedPropertyName(Index: Integer): string;
var
  PropertyCount: Integer;
begin
  PropertyCount := Ord(cpCustom) - Ord(cpInvalid) - 1;
  if Index < PropertyCount then
    Result := Names[TCssPropertyId(Ord(cpInvalid) + 1 + Index)]
  else
    Result := PropertyAliases[Index - PropertyCount].Alias;
end;

function Alias(const Lower: string): TCssPropertyId;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := System.High(PropertyAliases);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if PropertyAliases[Middle].Alias = Lower then
      Exit(PropertyByName(PropertyAliases[Middle].Target));
    if PropertyAliases[Middle].Alias < Lower then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Result := cpInvalid;
end;

function PropertyByName(const Name: string): TCssPropertyId;
var
  Lower: string;
  Low, High, Middle: Integer;
begin
  if IsCustomPropertyName(Name) then
    Exit(cpCustom);
  Lower := AsciiLowercase(Name);
  Low := 0;
  High := System.High(SortedNames);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if SortedNames[Middle] = Lower then
      Exit(SortedIds[Middle]);
    if SortedNames[Middle] < Lower then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Result := Alias(Lower);
end;

function PropertyInfo(Id: TCssPropertyId): TCssPropertyInfo;
begin
  Result := PropertyTable[Id];
end;

function PropertyGroup(Id: TCssPropertyId): TCssPropertyGroup;
begin
  Result := PropertyTable[Id].Group;
end;

function IsInheritedProperty(Id: TCssPropertyId): Boolean;
begin
  Result := PropertyTable[Id].Group in InheritedGroups;
end;

function PropertySlot(Id: TCssPropertyId): Integer;
begin
  Result := Slots[Id];
end;

function GroupSize(Group: TCssPropertyGroup): Integer;
begin
  Result := GroupSizes[Group];
end;

function PropertyAtSlot(Group: TCssPropertyGroup; Slot: Integer): TCssPropertyId;
begin
  Result := SlotProperties[Group][Slot];
end;

function PhysicalSide(Side: TCssLogicalSide; WritingMode: TCssWritingMode; RightToLeft: Boolean): TCssPhysicalSide;
begin
  case WritingMode of
    wmHorizontalTb:
      case Side of
        lsBlockStart: Result := psTop;
        lsBlockEnd: Result := psBottom;
        lsInlineStart: if RightToLeft then Result := psRight else Result := psLeft;
      else
        if RightToLeft then Result := psLeft else Result := psRight;
      end;
    wmVerticalRl, wmSidewaysRl:
      case Side of
        lsBlockStart: Result := psRight;
        lsBlockEnd: Result := psLeft;
        lsInlineStart: if RightToLeft then Result := psBottom else Result := psTop;
      else
        if RightToLeft then Result := psTop else Result := psBottom;
      end;
    wmVerticalLr:
      case Side of
        lsBlockStart: Result := psLeft;
        lsBlockEnd: Result := psRight;
        lsInlineStart: if RightToLeft then Result := psBottom else Result := psTop;
      else
        if RightToLeft then Result := psTop else Result := psBottom;
      end;
  else
    { sideways-lr: the inline direction runs bottom to top }
    case Side of
      lsBlockStart: Result := psLeft;
      lsBlockEnd: Result := psRight;
      lsInlineStart: if RightToLeft then Result := psTop else Result := psBottom;
    else
      if RightToLeft then Result := psBottom else Result := psTop;
    end;
  end;
end;

function SideProperty(First: TCssPropertyId; Side: TCssPhysicalSide): TCssPropertyId;
begin
  { First is the property for the top; right, bottom and left follow. }
  Result := TCssPropertyId(Ord(First) + Ord(Side));
end;

function PhysicalProperty(Id: TCssPropertyId; WritingMode: TCssWritingMode; RightToLeft: Boolean): TCssPropertyId;
var
  Side: TCssLogicalSide;
  Vertical: Boolean;
  StartSide, EndSide: TCssPhysicalSide;
  BlockStart, InlineStart: TCssPhysicalSide;
begin
  Vertical := WritingMode <> wmHorizontalTb;
  case Id of
    cpMarginBlockStart..cpBorderInlineEndColor:
      begin
        Side := TCssLogicalSide((Ord(Id) - Ord(cpMarginBlockStart)) mod 4);
        case (Ord(Id) - Ord(cpMarginBlockStart)) div 4 of
          0: Result := SideProperty(cpMarginTop, PhysicalSide(Side, WritingMode, RightToLeft));
          1: Result := SideProperty(cpPaddingTop, PhysicalSide(Side, WritingMode, RightToLeft));
          2: Result := SideProperty(cpTop, PhysicalSide(Side, WritingMode, RightToLeft));
          3: Result := SideProperty(cpBorderTopWidth, PhysicalSide(Side, WritingMode, RightToLeft));
          4: Result := SideProperty(cpBorderTopStyle, PhysicalSide(Side, WritingMode, RightToLeft));
        else
          Result := SideProperty(cpBorderTopColor, PhysicalSide(Side, WritingMode, RightToLeft));
        end;
      end;
    cpScrollMarginBlockStart..cpScrollMarginInlineEnd:
      Result := SideProperty(cpScrollMarginTop, PhysicalSide(TCssLogicalSide(Ord(Id) - Ord(cpScrollMarginBlockStart)),
        WritingMode, RightToLeft));
    cpScrollPaddingBlockStart..cpScrollPaddingInlineEnd:
      Result := SideProperty(cpScrollPaddingTop, PhysicalSide(TCssLogicalSide(Ord(Id) -
        Ord(cpScrollPaddingBlockStart)), WritingMode, RightToLeft));
    cpOverscrollBehaviorBlock: if Vertical then Result := cpOverscrollBehaviorX else Result := cpOverscrollBehaviorY;
    cpOverscrollBehaviorInline: if Vertical then Result := cpOverscrollBehaviorY else Result := cpOverscrollBehaviorX;
    cpInlineSize: if Vertical then Result := cpHeight else Result := cpWidth;
    cpBlockSize: if Vertical then Result := cpWidth else Result := cpHeight;
    cpMinInlineSize: if Vertical then Result := cpMinHeight else Result := cpMinWidth;
    cpMinBlockSize: if Vertical then Result := cpMinWidth else Result := cpMinHeight;
    cpMaxInlineSize: if Vertical then Result := cpMaxHeight else Result := cpMaxWidth;
    cpMaxBlockSize: if Vertical then Result := cpMaxWidth else Result := cpMaxHeight;
    cpBorderStartStartRadius, cpBorderStartEndRadius, cpBorderEndStartRadius, cpBorderEndEndRadius:
      begin
        { border-<block>-<inline>-radius }
        if (Id = cpBorderStartStartRadius) or (Id = cpBorderStartEndRadius) then
          BlockStart := PhysicalSide(lsBlockStart, WritingMode, RightToLeft)
        else
          BlockStart := PhysicalSide(lsBlockEnd, WritingMode, RightToLeft);
        if (Id = cpBorderStartStartRadius) or (Id = cpBorderEndStartRadius) then
          InlineStart := PhysicalSide(lsInlineStart, WritingMode, RightToLeft)
        else
          InlineStart := PhysicalSide(lsInlineEnd, WritingMode, RightToLeft);
        { Order the two sides as vertical (top/bottom) then horizontal. }
        if BlockStart in [psTop, psBottom] then
        begin
          StartSide := BlockStart;
          EndSide := InlineStart;
        end
        else
        begin
          StartSide := InlineStart;
          EndSide := BlockStart;
        end;
        if StartSide = psTop then
        begin
          if EndSide = psLeft then Result := cpBorderTopLeftRadius else Result := cpBorderTopRightRadius;
        end
        else if EndSide = psLeft then
          Result := cpBorderBottomLeftRadius
        else
          Result := cpBorderBottomRightRadius;
      end;
  else
    Result := Id;
  end;
end;

procedure Initialize;
var
  Id: TCssPropertyId;
  Count, Index, Other: Integer;
  SwapName: string;
  SwapId: TCssPropertyId;
  Group: TCssPropertyGroup;
begin
  Count := 0;
  SetLength(SortedNames, Ord(High(TCssPropertyId)) + 1);
  SetLength(SortedIds, Length(SortedNames));
  for Id := Succ(cpInvalid) to Pred(cpCustom) do
  begin
    Names[Id] := KebabName(GetEnumName(TypeInfo(TCssPropertyId), Ord(Id)));
    { cpWebkitLineClamp is -webkit-line-clamp. }
    if Copy(Names[Id], 1, 7) = 'webkit-' then
      Names[Id] := '-' + Names[Id];
    SortedNames[Count] := Names[Id];
    SortedIds[Count] := Id;
    Inc(Count);
  end;
  SetLength(SortedNames, Count);
  SetLength(SortedIds, Count);
  { Insertion sort: a few hundred names, once. }
  for Index := 1 to Count - 1 do
  begin
    Other := Index;
    while (Other > 0) and (SortedNames[Other - 1] > SortedNames[Other]) do
    begin
      SwapName := SortedNames[Other - 1];
      SortedNames[Other - 1] := SortedNames[Other];
      SortedNames[Other] := SwapName;
      SwapId := SortedIds[Other - 1];
      SortedIds[Other - 1] := SortedIds[Other];
      SortedIds[Other] := SwapId;
      Dec(Other);
    end;
  end;
  for Group := Low(TCssPropertyGroup) to High(TCssPropertyGroup) do
    GroupSizes[Group] := 0;
  for Id := Low(TCssPropertyId) to High(TCssPropertyId) do
  begin
    Slots[Id] := -1;
    Group := PropertyTable[Id].Group;
    if Group = pgNone then
      Continue;
    Slots[Id] := GroupSizes[Group];
    SetLength(SlotProperties[Group], GroupSizes[Group] + 1);
    SlotProperties[Group][GroupSizes[Group]] := Id;
    Inc(GroupSizes[Group]);
  end;
end;

initialization
  Initialize;
end.
