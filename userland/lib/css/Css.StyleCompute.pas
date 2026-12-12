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
  Computing values (CSS Cascading 5 section 4.4 and each property's
  "computed value" line): from the cascaded values of an element and
  its parent's computed style to its own computed style.

  Relative lengths become px (em against the element's font size, or
  the parent's for font-size itself; rem against the root's; viewport
  units against the viewport; container units fall back to the small
  viewport), percentages stay, currentcolor stays except in 'color',
  var() is substituted, 'inherit', 'initial' and 'unset' are applied,
  display is blockified for floats, absolutely positioned boxes, flex
  and grid items and the root, overflow's visible or clip on one axis
  becomes auto or hidden beside a scrolling other axis, and a border or
  outline whose style is none or hidden has a width of 0.

  A group nothing was declared for is not rebuilt: the element takes
  the parent's struct (inherited groups) or the initial one. Rebuilt
  structs are interned in the struct cache.
}
unit Css.StyleCompute;

{$mode objfpc}
{$H+}

interface

uses
  Css.Atoms, Css.Units, Css.Colors, Css.Values, Css.PropertyIds, Css.ComputedValues, Css.StyleStructs,
  Css.ComputedStyle, Css.Cascade, Css.CustomProperties, Css.RuleIndex, Css.MediaQueries, Css.SubstitutionCache,
  Css.AttrSubstitution;

type
  TCssInitialStructs = array[TCssStructGroup] of PCssStyleStruct;

  { The inline size of the nearest container answering the inline axis
    and the block size of the nearest one answering both, in px; a
    negative size when there is no such container. }
  TCssContainerSizesQuery = procedure(out InlineSize, BlockSize: Double) of object;

  TCssComputeContext = record
    Parent: TCssComputedStyle;
    IsRoot: Boolean;
    { The parent is a flex or grid container (Parent.BlockifiesChildren). }
    ParentBlockifies: Boolean;
    ParentFontSize, FontSize, RootFontSize: Double;
    LineHeight, RootLineHeight: Double;
    ViewportWidth, ViewportHeight: Double;
    { Device pixels per CSS pixel. }
    Resolution: Double;
    Color, ParentColor: TCssColor;
    DarkScheme: Boolean;
    EnvironmentDark: Boolean;
    { em and percentages relative to the parent's font size. }
    ForFontSize: Boolean;
    { The container query units' bases: asked of ContainerSizes when one
      is first met (the query containers' inline and block sizes, the
      small viewport's where there is none). }
    ContainerSizes: TCssContainerSizesQuery;
    ContainerSizesKnown: Boolean;
    ContainerInline, ContainerBlock: Double;
  end;

  TCssStyleComputer = class
  private
    FCache: TCssStructCache;
    FInitial: TCssInitialStructs;
    FIndex: TCssRuleIndex;
    FEnvironment: TCssMediaEnvironment;
    FSubstitutions: TCssSubstitutionCache;
    FContainerSizes: TCssContainerSizesQuery;
    FAttributes: TCssAttributeLookup;
    procedure BuildInitialStructs;
  public
    constructor Create(Cache: TCssStructCache; Index: TCssRuleIndex; const Environment: TCssMediaEnvironment);
    destructor Destroy; override;
    { A new style (one reference for the caller). RootStyle is the root
      element's style (nil when styling the root). }
    function Compute(var Cascaded: TCssCascadedValues; Parent, RootStyle: TCssComputedStyle;
      IsRoot: Boolean): TCssComputedStyle;
    { The style of an element nothing applies to, under Parent. }
    function InitialStyle: TCssComputedStyle;
    { The style of an anonymous box (or a box no rule styles) under
      Parent: Parent's inherited groups and custom properties, the
      initial values of the rest. }
    function AnonymousStyle(Parent: TCssComputedStyle): TCssComputedStyle;
    property InitialStructs: TCssInitialStructs read FInitial;
    { Where the next Compute finds the container query units' bases
      (nil: the small viewport's). }
    property ContainerSizes: TCssContainerSizesQuery read FContainerSizes write FContainerSizes;
    { The attributes of the element being computed, for attr(). }
    property Attributes: TCssAttributeLookup read FAttributes write FAttributes;
  end;

{ px of a length leaf in a context (the calc() resolver). }
function ResolveLengthLeaf(Value: Double; UnitValue: TCssUnit; Data: Pointer): Double;

implementation

uses
  SysUtils, Math, Css.Keywords, Css.Calc, Css.Tokens, Css.Properties, Css.PropertyTable,
  Css.InitialValues, Css.Grammar, Css.Shorthands, Css.AnchorParsers, Css.ColorParser, Css.Declarations, Css.ValueParser;

type
  PComputeContext = ^TCssComputeContext;

const
  FontSizeKeywords: array[0..7] of Double = (9, 10, 13, 16, 18, 24, 32, 48);
  { The medium font size of the monospace family, as in browsers. }
  MonospaceMediumSize = 13;
  InitialFontSize = 16;

function ResolveLengthLeaf(Value: Double; UnitValue: TCssUnit; Data: Pointer): Double;
var
  Context: PComputeContext;
  Em: Double;
  Inline, Block: Double;
begin
  Context := PComputeContext(Data);
  if Context^.ForFontSize then
    Em := Context^.ParentFontSize
  else
    Em := Context^.FontSize;
  Inline := Context^.ViewportWidth;
  Block := Context^.ViewportHeight;
  if UnitValue in [cuCqw, cuCqh, cuCqi, cuCqb, cuCqmin, cuCqmax] then
  begin
    if not Context^.ContainerSizesKnown then
    begin
      Context^.ContainerSizesKnown := True;
      Context^.ContainerInline := -1;
      Context^.ContainerBlock := -1;
      if Assigned(Context^.ContainerSizes) then
        Context^.ContainerSizes(Context^.ContainerInline, Context^.ContainerBlock);
    end;
    if Context^.ContainerInline >= 0 then
      Inline := Context^.ContainerInline;
    if Context^.ContainerBlock >= 0 then
      Block := Context^.ContainerBlock;
    case UnitValue of
      cuCqw, cuCqi: Exit(Value * Inline / 100);
      cuCqh, cuCqb: Exit(Value * Block / 100);
      cuCqmin: Exit(Value * Min(Inline, Block) / 100);
    else
      Exit(Value * Max(Inline, Block) / 100);
    end;
  end;
  case UnitValue of
    cuEm: Result := Value * Em;
    cuRem: Result := Value * Context^.RootFontSize;
    cuEx, cuCh: Result := Value * Em * 0.5;
    cuRex, cuRch: Result := Value * Context^.RootFontSize * 0.5;
    cuCap: Result := Value * Em * 0.7;
    cuRcap: Result := Value * Context^.RootFontSize * 0.7;
    cuIc: Result := Value * Em;
    cuRic: Result := Value * Context^.RootFontSize;
    cuLh: Result := Value * Context^.LineHeight;
    cuRlh: Result := Value * Context^.RootLineHeight;
    cuVw, cuSvw, cuLvw, cuDvw: Result := Value * Context^.ViewportWidth / 100;
    cuVh, cuSvh, cuLvh, cuDvh: Result := Value * Context^.ViewportHeight / 100;
    cuVi, cuSvi, cuLvi, cuDvi: Result := Value * Inline / 100;
    cuVb, cuSvb, cuLvb, cuDvb: Result := Value * Block / 100;
    cuVmin, cuSvmin, cuLvmin, cuDvmin:
      Result := Value * Min(Context^.ViewportWidth, Context^.ViewportHeight) / 100;
    cuVmax, cuSvmax, cuLvmax, cuDvmax:
      Result := Value * Max(Context^.ViewportWidth, Context^.ViewportHeight) / 100;
    cuPercent:
      if Context^.ForFontSize then
        Result := Value * Context^.ParentFontSize / 100
      else
        Result := Value;
  else
    Result := Value * CanonicalFactor(UnitValue);
  end;
end;

{ ---- making values absolute ---- }

function NeedsAbsolutizing(Value: TCssValue): Boolean;
var
  Index: Integer;
begin
  case Value.Kind of
    vkDimension: Result := (UnitCategory(Value.UnitValue) = ucLength) and (Value.UnitValue <> cuPx);
    vkCalc: Result := True;
    { A color's declared spelling computes to the color. }
    vkColor: Result := Value.Text <> '';
    vkList, vkFunction:
      begin
        if IsComputedColorFunction(Value) then
          Exit(True);
        for Index := 0 to Value.Count - 1 do
          if NeedsAbsolutizing(Value.Items[Index]) then
            Exit(True);
        Result := False;
      end;
  else
    Result := False;
  end;
end;

{ Value with its lengths in px (a new reference). }
function AbsolutizeValue(Value: TCssValue; var Context: TCssComputeContext): TCssValue;
var
  Index: Integer;
  Node: TCssCalcNode;
  Color: TCssColor;
begin
  if not NeedsAbsolutizing(Value) then
    Exit(Value.AddRef);
  { A color-mix() or light-dark() inside a value (a shadow's or a
    gradient stop's color) computes to the color it gives here. }
  if IsComputedColorFunction(Value) and ResolveColor(Value, Context.Color, Context.DarkScheme, Color) then
    Exit(NewColor(Color));
  case Value.Kind of
    vkColor: Result := NewColor(Value.Color);
    vkDimension:
      Result := NewDimension(ResolveLengthLeaf(Value.Number, Value.UnitValue, @Context), cuPx);
    vkCalc:
      begin
        Node := AbsolutizeCalc(Value.Calc, @ResolveLengthLeaf, @Context);
        if Node.IsLeaf and (Node.UnitValue = cuPx) then
        begin
          Result := NewDimension(CensorCalcResult(Node.Value), cuPx);
          Node.Free;
        end
        else if Node.IsLeaf and (Node.UnitValue = cuNone) then
        begin
          Result := NewNumber(CensorCalcResult(Node.Value));
          Node.Free;
        end
        else
          Result := NewCalc(Node);
      end;
  else
    begin
      if Value.Kind = vkList then
        Result := NewList(Value.Separator)
      else
        Result := NewFunction(Value.Text);
      Result.Text := Value.Text;
      Result.Separator := Value.Separator;
      for Index := 0 to Value.Count - 1 do
        Result.Add(AbsolutizeValue(Value.Items[Index], Context));
    end;
  end;
end;

{ ---- computing one value ---- }

function ComputeGeneric(Value: TCssValue; var Context: TCssComputeContext): TCssComputedValue;
var
  Absolute: TCssValue;
  Pixels, Percent: Double;
begin
  case Value.Kind of
    vkKeyword:
      if Value.Keyword = kwCurrentcolor then
        Result := ComputedCurrentColor
      else
        Result := ComputedKeyword(Value.Keyword);
    vkNumber: Result := ComputedNumber(Value.Number);
    vkInteger: Result := ComputedInteger(Round(Value.Number));
    vkPercentage: Result := ComputedPercentage(Value.Number);
    vkDimension:
      if UnitCategory(Value.UnitValue) = ucLength then
        Result := ComputedLength(ResolveLengthLeaf(Value.Number, Value.UnitValue, @Context))
      else
        Result := ComputedTree(Value.AddRef);
    vkColor: Result := ComputedColor(Value.Color);
    vkCalc:
      begin
        Absolute := AbsolutizeValue(Value, Context);
        if Absolute.Kind = vkDimension then
          Result := ComputedLength(Absolute.Number)
        else if Absolute.Kind = vkNumber then
          Result := ComputedNumber(Absolute.Number)
        else if CalcAsLengthPercentage(Absolute.Calc, Pixels, Percent) then
          Result := ComputedLengthPercentage(Pixels, Percent)
        else
        begin
          Result := ComputedCalc(Absolute);
          Exit;
        end;
        Absolute.Release;
      end;
  else
    Result := ComputedTree(AbsolutizeValue(Value, Context));
  end;
end;

function ComputeLineWidth(Value: TCssValue; var Context: TCssComputeContext): TCssComputedValue;
begin
  if Value.Kind = vkKeyword then
    case Value.Keyword of
      kwThin: Exit(ComputedLength(1));
      kwMedium: Exit(ComputedLength(3));
      kwThick: Exit(ComputedLength(5));
    end;
  Result := ComputeGeneric(Value, Context);
  if Result.Kind = cvLength then
    Result.Number := Max(0, Result.Number);
end;

{ Border widths snap to whole device pixels, at least one when not 0. }
procedure SnapBorderWidth(var Value: TCssComputedValue; Resolution: Double);
var
  DevicePixels: Double;
begin
  if (Value.Kind <> cvLength) or (Value.Number <= 0) then
    Exit;
  if Resolution <= 0 then
    Resolution := 1;
  DevicePixels := Value.Number * Resolution;
  if DevicePixels < 1 then
    DevicePixels := 1
  else
    DevicePixels := Floor(DevicePixels + 1E-6);
  Value.Number := DevicePixels / Resolution;
end;

function ComputeColorValue(Value: TCssValue; var Context: TCssComputeContext): TCssComputedValue;
var
  Color: TCssColor;
begin
  if Value.IsKeyword(kwCurrentcolor) then
    Exit(ComputedCurrentColor);
  if Value.Kind = vkKeyword then
  begin
    if IsSystemColorKeyword(Value.Keyword) then
      Exit(ComputedColor(SystemColor(Value.Keyword, Context.DarkScheme)));
    Exit(ComputedKeyword(Value.Keyword));
  end;
  if ResolveColor(Value, Context.Color, Context.DarkScheme, Color) then
    Result := ComputedColor(Color)
  else
    Result := ComputeGeneric(Value, Context);
end;

function ComputeFontWeight(Value: TCssValue; var Context: TCssComputeContext): TCssComputedValue;
var
  ParentWeight: Double;
begin
  ParentWeight := 400;
  if Context.Parent <> nil then
    ParentWeight := Context.Parent.Value(cpFontWeight)^.Number;
  if Value.Kind = vkKeyword then
    case Value.Keyword of
      kwNormal: Exit(ComputedNumber(400));
      kwBold: Exit(ComputedNumber(700));
      kwBolder:
        begin
          if ParentWeight < 350 then Exit(ComputedNumber(400));
          if ParentWeight < 550 then Exit(ComputedNumber(700));
          if ParentWeight < 900 then Exit(ComputedNumber(900));
          Exit(ComputedNumber(ParentWeight));
        end;
      kwLighter:
        begin
          if ParentWeight < 100 then Exit(ComputedNumber(ParentWeight));
          if ParentWeight < 550 then Exit(ComputedNumber(100));
          if ParentWeight < 750 then Exit(ComputedNumber(400));
          Exit(ComputedNumber(700));
        end;
    end;
  Result := ComputeGeneric(Value, Context);
  if Result.Kind = cvNumber then
    Result.Number := Max(1, Min(1000, Result.Number));
end;

function ComputeLineHeight(Value: TCssValue; var Context: TCssComputeContext): TCssComputedValue;
begin
  case Value.Kind of
    vkKeyword: Result := ComputedKeyword(Value.Keyword);
    vkNumber, vkInteger: Result := ComputedNumber(Value.Number);
    vkPercentage: Result := ComputedLength(Value.Number * Context.FontSize / 100);
  else
    begin
      Result := ComputeGeneric(Value, Context);
      if Result.Kind = cvPercentage then
        Result := ComputedLength(Result.Percent * Context.FontSize / 100)
      else if Result.Kind = cvLengthPercentage then
        Result := ComputedLength(Result.Number + Result.Percent * Context.FontSize / 100);
    end;
  end;
end;

function ComputeOpacity(Value: TCssValue; var Context: TCssComputeContext): TCssComputedValue;
var
  Number: Double;
begin
  case Value.Kind of
    vkNumber, vkInteger: Number := Value.Number;
    vkPercentage: Number := Value.Number / 100;
    vkCalc: Number := EvaluateCalc(Value.Calc, @ResolveLengthLeaf, @Context);
  else
    Number := 1;
  end;
  Result := ComputedNumber(Max(0, Min(1, Number)));
end;

function ComputeNumberValue(Value: TCssValue; var Context: TCssComputeContext; Integral: Boolean): TCssComputedValue;
var
  Number: Double;
begin
  if Value.Kind = vkCalc then
  begin
    Number := EvaluateCalc(Value.Calc, @ResolveLengthLeaf, @Context);
    if IsNan(Number) or IsInfinite(Number) then
      Number := 0;
    if Integral then
      Result := ComputedInteger(Round(Number))
    else
      Result := ComputedNumber(Number);
    Exit;
  end;
  Result := ComputeGeneric(Value, Context);
end;

function ComputeValue(Id: TCssPropertyId; Value: TCssValue; var Context: TCssComputeContext): TCssComputedValue;
begin
  if (Id = cpPositionArea) and (Value.Kind = vkList) then
    Exit(ComputedTree(ComputedPositionArea(Value)));
  case PropertyTable[Id].Compute of
    cmpColor, cmpForegroundColor: Result := ComputeColorValue(Value, Context);
    cmpLineWidth: Result := ComputeLineWidth(Value, Context);
    cmpFontWeight: Result := ComputeFontWeight(Value, Context);
    cmpLineHeight: Result := ComputeLineHeight(Value, Context);
    cmpOpacity: Result := ComputeOpacity(Value, Context);
    cmpNumber: Result := ComputeNumberValue(Value, Context, False);
    cmpInteger: Result := ComputeNumberValue(Value, Context, True);
  else
    Result := ComputeGeneric(Value, Context);
  end;
end;

{ ---- font size and color, which others depend on ---- }

function ComputeFontSize(Value: TCssValue; var Context: TCssComputeContext): Double;
var
  Saved: Boolean;
begin
  Result := Context.ParentFontSize;
  if Value = nil then
    Exit;
  Saved := Context.ForFontSize;
  Context.ForFontSize := True;
  try
    case Value.Kind of
      vkKeyword:
        case Value.Keyword of
          kwXxSmall..kwXxxLarge: Result := FontSizeKeywords[Ord(Value.Keyword) - Ord(kwXxSmall)];
          kwLarger: Result := Context.ParentFontSize * 1.2;
          kwSmaller: Result := Context.ParentFontSize / 1.2;
          kwInitial: Result := InitialFontSize;
        end;
      vkDimension: Result := ResolveLengthLeaf(Value.Number, Value.UnitValue, @Context);
      vkPercentage: Result := Context.ParentFontSize * Value.Number / 100;
      vkCalc: Result := EvaluateCalc(Value.Calc, @ResolveLengthLeaf, @Context);
    end;
  finally
    Context.ForFontSize := Saved;
  end;
  if IsNan(Result) or (Result < 0) then
    Result := 0;
end;

{ Whether a font-family value's first generic family is monospace (the
  family whose medium size is 13px). }
function FamilyIsMonospace(Value: TCssValue): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Value = nil then
    Exit;
  case Value.Kind of
    vkKeyword: Result := Value.Keyword = kwMonospace;
    vkList:
      for Index := 0 to Value.Count - 1 do
        if Value.Items[Index].Kind = vkKeyword then
          case Value.Items[Index].Keyword of
            kwMonospace: Exit(True);
            kwSerif, kwSansSerif, kwCursive, kwFantasy, kwSystemUi, kwUiSerif, kwUiSansSerif, kwUiMonospace,
            kwUiRounded, kwMath, kwEmoji, kwFangsong: Exit(False);
          end;
  end;
end;

{ Whether a font size is only relative to the parent's (em, percentages,
  larger, smaller), so a keyword-derived parent size keeps being one. }
function RelativeToParentOnly(Value: TCssValue; var Context: TCssComputeContext): Boolean;
var
  Probe: TCssComputeContext;
  Size, Doubled: Double;
begin
  Probe := Context;
  Size := ComputeFontSize(Value, Probe);
  Probe.ParentFontSize := Context.ParentFontSize * 2;
  Doubled := ComputeFontSize(Value, Probe);
  Result := (Context.ParentFontSize > 0) and (Size > 0) and (Abs(Doubled - 2 * Size) < 1e-6 * Size);
end;

{ The font size Value gives under text zoom: its absolute part (lengths,
  keywords) multiplied by Zoom, the part relative to the parent's or the
  root's size (em, percentages, larger, rem) left, since those sizes are
  zoomed already. Font sizes are linear in the parent's and the root's,
  so computing again with both doubled tells the parts apart. }
function ZoomedFontSize(Value: TCssValue; var Context: TCssComputeContext; Zoom: Double): Double;
var
  Probe: TCssComputeContext;
  Doubled, AbsolutePart: Double;
begin
  Result := ComputeFontSize(Value, Context);
  if (Zoom <= 0) or (Zoom = 1) then
    Exit;
  Probe := Context;
  Probe.ParentFontSize := Context.ParentFontSize * 2;
  Probe.RootFontSize := Context.RootFontSize * 2;
  Doubled := ComputeFontSize(Value, Probe);
  AbsolutePart := 2 * Result - Doubled;
  Result := Result + (Zoom - 1) * AbsolutePart;
  if IsNan(Result) or (Result < 0) then
    Result := 0;
end;

{ Whether a color-scheme value lets the dark scheme be used. }
function SchemeIsDark(Value: TCssValue): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Value = nil then
    Exit;
  if Value.IsKeyword(kwDark) then
    Exit(True);
  if Value.Kind = vkList then
    for Index := 0 to Value.Count - 1 do
      if Value.Items[Index].IsKeyword(kwDark) then
        Exit(True);
end;

function IsCssWide(Value: TCssValue; Keyword: TCssKeyword): Boolean; inline;
begin
  Result := (Value <> nil) and (Value.Kind = vkKeyword) and (Value.Keyword = Keyword);
end;

{ ---- custom properties ---- }

type
  TCustomState = (csDone, csPending, csResolving, csInCycle);

  TCustomResolution = record
    Cascaded: ^TCssCascadedValues;
    Properties: TCssCustomProperties;
    States: array of TCustomState;
    Stack: array of Integer;
    Depth: Integer;
  end;
  PCustomResolution = ^TCustomResolution;

function ResolveCustom(var Resolution: TCustomResolution; Index: Integer): Boolean; forward;

function CustomLookup(Name: TCssAtom; out Tokens: TCssTokenArray; Data: Pointer): Boolean;
var
  Resolution: PCustomResolution;
  Index, StackIndex: Integer;
begin
  Resolution := PCustomResolution(Data);
  for Index := 0 to Resolution^.Cascaded^.CustomCount - 1 do
    if Resolution^.Cascaded^.CustomNames[Index] = Name then
    begin
      case Resolution^.States[Index] of
        csResolving, csInCycle:
          begin
            { A cycle: everything on the stack from Index up is in it. }
            for StackIndex := Resolution^.Depth - 1 downto 0 do
            begin
              Resolution^.States[Resolution^.Stack[StackIndex]] := csInCycle;
              if Resolution^.Stack[StackIndex] = Index then
                Break;
            end;
            Tokens := nil;
            Exit(False);
          end;
        csPending: ResolveCustom(Resolution^, Index);
      end;
      Break;
    end;
  Result := Resolution^.Properties.Find(Name, Tokens);
end;

function ResolveCustom(var Resolution: TCustomResolution; Index: Integer): Boolean;
var
  Output: TCssTokenArray;
  Name: TCssAtom;
  Valid: Boolean;
begin
  Name := Resolution.Cascaded^.CustomNames[Index];
  Resolution.States[Index] := csResolving;
  if Resolution.Depth >= Length(Resolution.Stack) then
    SetLength(Resolution.Stack, Resolution.Depth * 2 + 8);
  Resolution.Stack[Resolution.Depth] := Index;
  Inc(Resolution.Depth);
  Valid := SubstituteVariables(Resolution.Cascaded^.CustomValues[Index].Tokens, @CustomLookup, @Resolution, Output);
  Dec(Resolution.Depth);
  if Resolution.States[Index] = csInCycle then
    Valid := False;
  if Valid then
    Resolution.Properties.Put(Name, Output)
  else
    Resolution.Properties.Remove(Name);
  if Resolution.States[Index] <> csInCycle then
    Resolution.States[Index] := csDone;
  Result := Valid;
end;

{ Whether an element declaring no custom property has exactly its
  parent's set: every registered (@property) property that does not
  inherit has its initial value there (or none, without one) and every
  registered one with an initial value is there. }
function ParentSetCarriesOver(ParentSet: TCssCustomProperties; Index: TCssRuleIndex): Boolean;
var
  Item: Integer;
  Registered: TCssRegisteredProperty;
  Tokens: TCssTokenArray;
  Present: Boolean;
begin
  for Item := 0 to Index.RegisteredCount - 1 do
  begin
    Registered := Index.RegisteredAt(Item);
    Present := ParentSet.Find(Registered.Name, Tokens);
    if not Registered.Inherits then
    begin
      if Present <> Registered.Rule.HasInitialValue then
        Exit(False);
      if Present and (Pointer(Tokens) <> Pointer(Registered.Rule.InitialValue)) then
        Exit(False);
    end
    else if Registered.Rule.HasInitialValue and not Present then
      Exit(False);
  end;
  Result := True;
end;

{ The element's own declarations without var() in them, in Properties. }
procedure ApplyPlainCustomDeclarations(const Cascaded: TCssCascadedValues; ParentSet,
  Properties: TCssCustomProperties);
var
  CustomIndex: Integer;
  Name: TCssAtom;
  Value: TCssValue;
  Tokens: TCssTokenArray;
begin
  for CustomIndex := 0 to Cascaded.CustomCount - 1 do
  begin
    Name := Cascaded.CustomNames[CustomIndex];
    Value := Cascaded.CustomValues[CustomIndex];
    if Value = nil then
      Continue;
    if Value.Kind = vkKeyword then
    begin
      case Value.Keyword of
        kwInitial: Properties.Remove(Name);
        kwInherit:
          if ParentSet.Find(Name, Tokens) then
            Properties.Put(Name, Tokens)
          else
            Properties.Remove(Name);
      end;
      { unset: inherited (already there from the parent). }
    end
    else if not HasVariableReference(Value.Tokens) then
      Properties.Put(Name, Value.Tokens);
  end;
end;

{ The element's own declarations with var() in them, substituted in
  dependency order (a cycle makes its members invalid). }
procedure ResolveCustomReferences(var Cascaded: TCssCascadedValues; Properties: TCssCustomProperties);
var
  Resolution: TCustomResolution;
  CustomIndex: Integer;
  Value: TCssValue;
  AnyPending: Boolean;
begin
  Resolution.Cascaded := @Cascaded;
  Resolution.Properties := Properties;
  Resolution.States := nil;
  SetLength(Resolution.States, Cascaded.CustomCount);
  Resolution.Stack := nil;
  Resolution.Depth := 0;
  AnyPending := False;
  for CustomIndex := 0 to Cascaded.CustomCount - 1 do
  begin
    Value := Cascaded.CustomValues[CustomIndex];
    if (Value <> nil) and (Value.Kind = vkUnparsed) and HasVariableReference(Value.Tokens) then
    begin
      Resolution.States[CustomIndex] := csPending;
      AnyPending := True;
    end
    else
      Resolution.States[CustomIndex] := csDone;
  end;
  if not AnyPending then
    Exit;
  for CustomIndex := 0 to Cascaded.CustomCount - 1 do
    if Resolution.States[CustomIndex] = csPending then
      ResolveCustom(Resolution, CustomIndex);
end;

{ The element's custom property set (a new reference). The parent's is
  shared when nothing changes it; else the new set is layered over it
  (Css.CustomProperties). }
function ComputeCustomProperties(var Cascaded: TCssCascadedValues; Parent: TCssComputedStyle;
  Index: TCssRuleIndex): TCssCustomProperties;
var
  Item: Integer;
  ParentSet: TCssCustomProperties;
  Registered: TCssRegisteredProperty;
  Tokens: TCssTokenArray;
begin
  ParentSet := nil;
  if Parent <> nil then
    ParentSet := Parent.Custom;
  if (Cascaded.CustomCount = 0) and (not Index.HasRegisteredProperties or ParentSetCarriesOver(ParentSet, Index)) then
    Exit(ParentSet.AddRef);
  Result := TCssCustomProperties.Over(ParentSet);
  { Registered properties: non-inherited ones start from their initial
    value on every element; every initial value is there at the root. }
  for Item := 0 to Index.RegisteredCount - 1 do
  begin
    Registered := Index.RegisteredAt(Item);
    if not Registered.Inherits then
      Result.Remove(Registered.Name);
  end;
  ApplyPlainCustomDeclarations(Cascaded, ParentSet, Result);
  ResolveCustomReferences(Cascaded, Result);
  { Registered initial values where nothing gave a value. }
  for Item := 0 to Index.RegisteredCount - 1 do
  begin
    Registered := Index.RegisteredAt(Item);
    if Registered.Rule.HasInitialValue and not Result.Find(Registered.Name, Tokens) then
      Result.Put(Registered.Name, Registered.Rule.InitialValue);
  end;
  Result := Result.Finish(ParentSet);
end;

{ ---- the computer ---- }

constructor TCssStyleComputer.Create(Cache: TCssStructCache; Index: TCssRuleIndex;
  const Environment: TCssMediaEnvironment);
begin
  inherited Create;
  FCache := Cache;
  FIndex := Index;
  FEnvironment := Environment;
  FSubstitutions := TCssSubstitutionCache.Create;
  BuildInitialStructs;
end;

destructor TCssStyleComputer.Destroy;
var
  Group: TCssStructGroup;
begin
  for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
    ReleaseStruct(FInitial[Group]);
  FSubstitutions.Free;
  inherited Destroy;
end;

{ Flex and grid containers blockify their children, and so does the
  legacy -webkit-box, laid out as flex, unless it clamps lines (then it
  is a block container: Web.Layout.LineClamp); so does display: contents
  inside one, whose children are the container's items. }
function ChildrenAreBlockified(Style: TCssComputedStyle; ParentBlockifies: Boolean): Boolean;
var
  Display: TCssKeyword;
  Clamp: PCssComputedValue;
begin
  Display := Style.Keyword(cpDisplay);
  if KeywordIn(Display, [kwWebkitBox, kwWebkitInlineBox]) then
  begin
    Clamp := Style.Value(cpWebkitLineClamp);
    Exit(not (KeywordIn(Style.Keyword(cpWebkitBoxOrient), [kwVertical, kwBlockAxis]) and
      (Clamp^.Kind in [cvInteger, cvNumber]) and (Clamp^.Number >= 1)));
  end;
  Result := KeywordIn(Display, [kwFlex, kwInlineFlex, kwGrid, kwInlineGrid]) or
    ((Display = kwContents) and ParentBlockifies);
end;

{ overflow-x and overflow-y: when one is neither visible nor clip, the
  other's visible computes to auto and its clip to hidden (a box cannot
  scroll on one axis and spill out on the other). }
procedure FixOverflowPair(OverflowX, OverflowY: PCssComputedValue);

  procedure Adjust(Value: PCssComputedValue);
  begin
    case KeywordOfComputed(Value^) of
      kwVisible: Value^ := ComputedKeyword(kwAuto);
      kwClip: Value^ := ComputedKeyword(kwHidden);
    end;
  end;

var
  ScrollsX, ScrollsY: Boolean;
begin
  if (OverflowX^.Kind <> cvKeyword) or (OverflowY^.Kind <> cvKeyword) then
    Exit;
  ScrollsX := not KeywordIn(KeywordOfComputed(OverflowX^), [kwVisible, kwClip]);
  ScrollsY := not KeywordIn(KeywordOfComputed(OverflowY^), [kwVisible, kwClip]);
  if ScrollsX and not ScrollsY then
    Adjust(OverflowY)
  else if ScrollsY and not ScrollsX then
    Adjust(OverflowX);
end;

procedure ApplyFixups(Struct: PCssStyleStruct; var Context: TCssComputeContext);
const
  WidthOf: array[0..3] of TCssPropertyId = (cpBorderTopWidth, cpBorderRightWidth, cpBorderBottomWidth,
    cpBorderLeftWidth);
  StyleOf: array[0..3] of TCssPropertyId = (cpBorderTopStyle, cpBorderRightStyle, cpBorderBottomStyle,
    cpBorderLeftStyle);
var
  Side: Integer;
  Style: TCssKeyword;
  Width, Display, Position, FloatValue: PCssComputedValue;
  Blockify: Boolean;
  NewDisplay: TCssKeyword;
begin
  case Struct^.Group of
    pgBorder:
      for Side := 0 to 3 do
      begin
        Width := StructValue(Struct, PropertySlot(WidthOf[Side]));
        Style := KeywordOfComputed(StructValue(Struct, PropertySlot(StyleOf[Side]))^);
        if (Style = kwNone) or (Style = kwHidden) then
          Width^ := ComputedLength(0)
        else
          SnapBorderWidth(Width^, Context.Resolution);
      end;
    { An outline's and a column rule's width stay with no style (the
      painters skip them), as browsers report them. }
    pgOutline:
      SnapBorderWidth(StructValue(Struct, PropertySlot(cpOutlineWidth))^, Context.Resolution);
    pgColumn:
      SnapBorderWidth(StructValue(Struct, PropertySlot(cpColumnRuleWidth))^, Context.Resolution);
    pgBox:
      begin
        FixOverflowPair(StructValue(Struct, PropertySlot(cpOverflowX)), StructValue(Struct, PropertySlot(cpOverflowY)));
        Display := StructValue(Struct, PropertySlot(cpDisplay));
        Position := StructValue(Struct, PropertySlot(cpPosition));
        FloatValue := StructValue(Struct, PropertySlot(cpFloat));
        if KeywordIn(KeywordOfComputed(Position^), [kwAbsolute, kwFixed]) then
          FloatValue^ := ComputedKeyword(kwNone);
        Blockify := Context.IsRoot or Context.ParentBlockifies or not IsComputedKeyword(FloatValue^, kwNone) or
          KeywordIn(KeywordOfComputed(Position^), [kwAbsolute, kwFixed]);
        if Blockify then
        begin
          NewDisplay := KeywordOfComputed(Display^);
          case NewDisplay of
            kwInline, kwInlineBlock, kwRunIn, kwTableRowGroup, kwTableHeaderGroup, kwTableFooterGroup,
            kwTableRow, kwTableCell, kwTableColumnGroup, kwTableColumn, kwTableCaption, kwRubyBase,
            kwRubyText, kwRubyBaseContainer, kwRubyTextContainer, kwRuby, kwMath:
              NewDisplay := kwBlock;
            kwInlineTable: NewDisplay := kwTable;
            kwInlineFlex: NewDisplay := kwFlex;
            kwInlineGrid: NewDisplay := kwGrid;
            kwWebkitInlineBox: NewDisplay := kwWebkitBox;
            kwContents:
              if Context.IsRoot then
                NewDisplay := kwBlock;
            kwInvalid:
              { A two value display: inline list-item and the like. }
              if (Display^.Kind = cvValue) and (Display^.Data <> nil) and (Display^.Data.Count >= 1) and
                Display^.Data.Items[0].IsKeyword(kwInline) then
              begin
                ReleaseComputed(Display^);
                Display^ := ComputedKeyword(kwListItem);
              end;
          end;
          if (NewDisplay <> kwInvalid) and (Display^.Kind = cvKeyword) then
            Display^ := ComputedKeyword(NewDisplay);
        end;
      end;
  end;
end;

procedure TCssStyleComputer.BuildInitialStructs;
var
  Group: TCssStructGroup;
  Slot: Integer;
  Context: TCssComputeContext;
  Id: TCssPropertyId;
  Struct: PCssStyleStruct;
begin
  Context := Default(TCssComputeContext);
  Context.ParentFontSize := InitialFontSize;
  Context.FontSize := InitialFontSize;
  Context.RootFontSize := InitialFontSize;
  Context.LineHeight := InitialFontSize * 1.2;
  Context.RootLineHeight := Context.LineHeight;
  Context.ViewportWidth := FEnvironment.Width;
  Context.ViewportHeight := FEnvironment.Height;
  Context.Resolution := FEnvironment.Resolution;
  Context.EnvironmentDark := FEnvironment.DarkColorScheme;
  Context.Color := SystemColor(kwCanvastext, False);
  Context.ParentColor := Context.Color;
  for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
  begin
    Struct := NewStruct(Group);
    for Slot := 0 to Struct^.Count - 1 do
    begin
      Id := PropertyAtSlot(Group, Slot);
      if Id = cpFontSize then
        Struct^.Values[Slot] := ComputedLength(InitialFontSize)
      else
        Struct^.Values[Slot] := ComputeValue(Id, InitialValue(Id), Context);
    end;
    ApplyFixups(Struct, Context);
    FCache.Intern(Struct);
    FInitial[Group] := Struct;
  end;
end;

function TCssStyleComputer.InitialStyle: TCssComputedStyle;
var
  Group: TCssStructGroup;
begin
  Result := TCssComputedStyle.Create;
  for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
  begin
    Result.Structs[Group] := FInitial[Group];
    AddRefStruct(FInitial[Group]);
  end;
end;

function TCssStyleComputer.AnonymousStyle(Parent: TCssComputedStyle): TCssComputedStyle;
var
  Group: TCssStructGroup;
begin
  if Parent = nil then
    Exit(InitialStyle);
  Result := TCssComputedStyle.Create;
  for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
  begin
    if Group in InheritedGroups then
      Result.Structs[Group] := Parent.Structs[Group]
    else
      Result.Structs[Group] := FInitial[Group];
    AddRefStruct(Result.Structs[Group]);
  end;
  Result.Custom := Parent.Custom.AddRef;
end;

type
  { Values made while substituting var(), released after computing. }
  TResolvedValues = record
    Values: array of TCssValue;
    Count: Integer;
  end;

procedure Keep(var Resolved: TResolvedValues; Value: TCssValue);
begin
  if Resolved.Count >= Length(Resolved.Values) then
    SetLength(Resolved.Values, Resolved.Count * 2 + 8);
  Resolved.Values[Resolved.Count] := Value;
  Inc(Resolved.Count);
end;

function PropertiesLookup(Name: TCssAtom; out Tokens: TCssTokenArray; Data: Pointer): Boolean;
begin
  Result := TCssCustomProperties(Data).Find(Name, Tokens);
end;

{ Whether the shorthand's longhand Longhand is physical Id. }
function LonghandIs(Longhand, Id: TCssPropertyId; const Cascaded: TCssCascadedValues): Boolean;
begin
  Result := (Longhand = Id) or (IsLogical(Longhand) and
    (PhysicalProperty(Longhand, Cascaded.WritingMode, Cascaded.RightToLeft) = Id));
end;

{ Substitutes and parses an unparsed (var()) declaration: the value for
  physical Id (a new reference), nil when it is invalid at computed-value
  time. A shorthand's other longhands go into the cache, since their own
  declarations are this same value. }
function SubstituteUnparsed(Id: TCssPropertyId; Value: TCssValue; Properties: TCssCustomProperties;
  const Cascaded: TCssCascadedValues; Cache: TCssSubstitutionCache; Attributes: TCssAttributeLookup): TCssValue;
var
  Tokens, WithAttributes: TCssTokenArray;
  Cursor: TCssTokenCursor;
  Keyword: TCssKeyword;
  Shorthand, Physical: TCssPropertyId;
  Longhands: TCssPropertyIdArray;
  Values: TCssValueArray;
  Index: Integer;
begin
  Result := nil;
  if not SubstituteVariables(Value.Tokens, @PropertiesLookup, Properties, Tokens) then
    Exit;
  if HasAttrFunction(Tokens) then
  begin
    if not SubstituteAttributes(Tokens, Attributes, WithAttributes) then
      Exit;
    Tokens := WithAttributes;
  end;
  Cursor := TrimRange(TCssTokenCursor.Create(Tokens));
  if Cursor.AtEnd then
    Exit;
  Keyword := PeekKeyword(Cursor);
  if CssWideKeyword(Keyword) then
  begin
    Cursor.NextNonWhitespace;
    if Cursor.AtEndIgnoringWhitespace then
      Exit(NewKeyword(Keyword));
    Cursor := TrimRange(TCssTokenCursor.Create(Tokens));
  end;
  if Value.Shorthand < 0 then
    Exit(ParseLonghandValue(Id, Cursor));
  Shorthand := TCssPropertyId(Value.Shorthand);
  if not ExpandShorthand(Shorthand, Cursor, Values) then
    Exit;
  Longhands := ShorthandLonghands(Shorthand);
  for Index := 0 to High(Longhands) do
  begin
    if (Result = nil) and LonghandIs(Longhands[Index], Id, Cascaded) then
      Result := Values[Index]
    else
    begin
      Physical := Longhands[Index];
      if IsLogical(Physical) then
        Physical := PhysicalProperty(Physical, Cascaded.WritingMode, Cascaded.RightToLeft);
      if Cache <> nil then
        Cache.Store(SubstitutionKey(Value, Properties, Physical, Cascaded.WritingMode, Cascaded.RightToLeft),
          Values[Index]);
      Values[Index].Release;
    end;
  end;
end;

{ The value of an unparsed (var()) declaration for physical Id, or nil
  when it is invalid at computed-value time; remembered for the next
  element with the same declaration and custom properties. }
function ResolveUnparsed(Id: TCssPropertyId; Value: TCssValue; Properties: TCssCustomProperties;
  const Cascaded: TCssCascadedValues; Cache: TCssSubstitutionCache; var Resolved: TResolvedValues;
  Attributes: TCssAttributeLookup): TCssValue;
var
  Key: TCssSubstitutionKey;
begin
  { attr() differs between elements with the same declaration. }
  if HasAttrFunction(Value.Tokens) then
  begin
    Result := SubstituteUnparsed(Id, Value, Properties, Cascaded, nil, Attributes);
    if Result <> nil then
      Keep(Resolved, Result);
    Exit;
  end;
  Key := SubstitutionKey(Value, Properties, Id, Cascaded.WritingMode, Cascaded.RightToLeft);
  if Cache.Find(Key, Result) then
    Result := Result.AddRef
  else
  begin
    Result := SubstituteUnparsed(Id, Value, Properties, Cascaded, Cache, Attributes);
    Cache.Store(Key, Result);
  end;
  if Result <> nil then
    Keep(Resolved, Result);
end;

function TCssStyleComputer.Compute(var Cascaded: TCssCascadedValues; Parent, RootStyle: TCssComputedStyle;
  IsRoot: Boolean): TCssComputedStyle;
var
  Context: TCssComputeContext;
  Resolved: TResolvedValues;
  Id: TCssPropertyId;
  Group: TCssStructGroup;
  Slot, Index: Integer;
  Value: TCssValue;
  Struct, InheritedStruct: PCssStyleStruct;
  AnySet, IsInherited: Boolean;
  FontSizeValue, ColorValue: TCssComputedValue;
  FamilyValue: TCssValue;
  Monospace: Boolean;
  MediumSize, ParentFactor, KeywordFactor: Double;
  ColorScheme: TCssValue;
  LineHeightValue: TCssComputedValue;
  TextZoom: Double;
begin
  TextZoom := FEnvironment.TextZoom;
  if TextZoom <= 0 then
    TextZoom := 1;
  Result := TCssComputedStyle.Create;
  Resolved.Values := nil;
  Resolved.Count := 0;
  try
    Result.Custom := ComputeCustomProperties(Cascaded, Parent, FIndex);
    { var() first, so that every value below is parsed. }
    for Id := Succ(cpInvalid) to High(TCssPhysicalId) do
    begin
      Value := Cascaded.Values[Id];
      if (Value <> nil) and (Value.Kind = vkUnparsed) then
      begin
        Value := ResolveUnparsed(Id, Value, Result.Custom, Cascaded, FSubstitutions, Resolved, FAttributes);
        { Invalid at computed-value time: as unset. }
        if Value = nil then
        begin
          Value := NewKeyword(kwUnset);
          Keep(Resolved, Value);
        end;
        Cascaded.Values[Id] := Value;
      end;
    end;

    Context := Default(TCssComputeContext);
    Context.Parent := Parent;
    Context.IsRoot := IsRoot;
    Context.ParentBlockifies := (Parent <> nil) and Parent.BlockifiesChildren;
    Context.ContainerSizes := FContainerSizes;
    Context.ViewportWidth := FEnvironment.Width;
    Context.ViewportHeight := FEnvironment.Height;
    Context.Resolution := FEnvironment.Resolution;
    Context.EnvironmentDark := FEnvironment.DarkColorScheme;
    if Parent <> nil then
    begin
      Context.ParentFontSize := Parent.FontSize;
      Context.ParentColor := Parent.Color;
    end
    else
    begin
      Context.ParentFontSize := InitialFontSize * TextZoom;
      Context.ParentColor := SystemColor(kwCanvastext, Context.EnvironmentDark);
    end;
    if RootStyle <> nil then
      Context.RootFontSize := RootStyle.FontSize
    else
      Context.RootFontSize := InitialFontSize * TextZoom;
    Context.RootLineHeight := Context.RootFontSize * 1.2;

    { color-scheme decides which system colors are used. }
    ColorScheme := Cascaded.Values[cpColorScheme];
    if (ColorScheme = nil) or IsCssWide(ColorScheme, kwInherit) or IsCssWide(ColorScheme, kwUnset) then
    begin
      ColorScheme := nil;
      if Parent <> nil then
        ColorScheme := Parent.Value(cpColorScheme)^.Data;
    end;
    Context.DarkScheme := Context.EnvironmentDark and SchemeIsDark(ColorScheme);

    { Font size: em and percentages against the parent's. A size from a
      keyword follows the family's medium size (13px for monospace). }
    MediumSize := InitialFontSize * TextZoom;
    FamilyValue := Cascaded.Values[cpFontFamily];
    if (FamilyValue = nil) or IsCssWide(FamilyValue, kwInherit) or IsCssWide(FamilyValue, kwUnset) then
    begin
      FamilyValue := nil;
      Monospace := False;
      if Parent <> nil then
        case Parent.Value(cpFontFamily)^.Kind of
          cvValue: Monospace := FamilyIsMonospace(Parent.Value(cpFontFamily)^.Data);
          cvKeyword: Monospace := Parent.Keyword(cpFontFamily) = kwMonospace;
        end;
    end
    else
      Monospace := not IsCssWide(FamilyValue, kwInitial) and FamilyIsMonospace(FamilyValue);
    if Monospace then
      MediumSize := MediumSize * MonospaceMediumSize / InitialFontSize;
    if Parent <> nil then
      ParentFactor := Parent.FontSizeKeywordFactor
    else
      ParentFactor := 1;
    KeywordFactor := 0;
    Value := Cascaded.Values[cpFontSize];
    if (Value = nil) or IsCssWide(Value, kwInherit) or IsCssWide(Value, kwUnset) then
    begin
      Context.FontSize := Context.ParentFontSize;
      KeywordFactor := ParentFactor;
    end
    else if IsCssWide(Value, kwInitial) then
      KeywordFactor := 1
    else if (Value.Kind = vkKeyword) and KeywordIn(Value.Keyword, [kwXxSmall, kwXSmall, kwSmall, kwMedium,
      kwLarge, kwXLarge, kwXxLarge, kwXxxLarge]) then
      KeywordFactor := FontSizeKeywords[Ord(Value.Keyword) - Ord(kwXxSmall)] / InitialFontSize
    else if (ParentFactor > 0) and RelativeToParentOnly(Value, Context) then
    begin
      { em and percentages of a keyword-derived size: against the parent's
        keyword size in this family. }
      Context.ParentFontSize := ParentFactor * MediumSize;
      Context.FontSize := ComputeFontSize(Value, Context);
      KeywordFactor := Context.FontSize / MediumSize;
      if Parent <> nil then
        Context.ParentFontSize := Parent.FontSize
      else
        Context.ParentFontSize := InitialFontSize * TextZoom;
    end
    else
      Context.FontSize := ZoomedFontSize(Value, Context, TextZoom);
    if KeywordFactor > 0 then
      Context.FontSize := KeywordFactor * MediumSize;
    Result.FontSizeKeywordFactor := KeywordFactor;
    if IsRoot then
      Context.RootFontSize := Context.FontSize;
    FontSizeValue := ComputedLength(Context.FontSize);

    { The color: currentcolor in it is the parent's color. }
    Value := Cascaded.Values[cpColor];
    Context.Color := Context.ParentColor;
    if (Value <> nil) and not (IsCssWide(Value, kwInherit) or IsCssWide(Value, kwUnset)) then
    begin
      if IsCssWide(Value, kwInitial) then
        Context.Color := SystemColor(kwCanvastext, Context.DarkScheme)
      else if Value.IsKeyword(kwCurrentcolor) then
        Context.Color := Context.ParentColor
      else
      begin
        Context.Color := Context.ParentColor;
        ColorValue := ComputeColorValue(Value, Context);
        Context.Color := ComputedToColor(ColorValue, Context.ParentColor);
      end;
    end;
    ColorValue := ComputedColor(Context.Color);

    { The line height, for lh units. }
    Context.LineHeight := Context.FontSize * 1.2;

    for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
    begin
      IsInherited := Group in InheritedGroups;
      if (Parent <> nil) and IsInherited then
        InheritedStruct := Parent.Structs[Group]
      else
        InheritedStruct := FInitial[Group];
      AnySet := (Group = pgBox) and (IsRoot or Context.ParentBlockifies);
      for Slot := 0 to GroupSize(Group) - 1 do
        if Cascaded.Values[PropertyAtSlot(Group, Slot)] <> nil then
        begin
          AnySet := True;
          Break;
        end;
      if (Parent = nil) and ((Group = pgFont) or (Group = pgInheritedText)) then
        AnySet := True;
      if not AnySet then
      begin
        Result.Structs[Group] := InheritedStruct;
        AddRefStruct(InheritedStruct);
        Continue;
      end;
      Struct := NewStruct(Group);
      for Slot := 0 to Struct^.Count - 1 do
      begin
        Id := PropertyAtSlot(Group, Slot);
        if Id = cpFontSize then
        begin
          Struct^.Values[Slot] := FontSizeValue;
          Continue;
        end;
        if Id = cpColor then
        begin
          Struct^.Values[Slot] := ColorValue;
          Continue;
        end;
        Value := Cascaded.Values[Id];
        if (Value = nil) or IsCssWide(Value, kwUnset) then
        begin
          if IsInherited and (Parent <> nil) then
            Struct^.Values[Slot] := Parent.Structs[Group]^.Values[Slot]
          else
            Struct^.Values[Slot] := FInitial[Group]^.Values[Slot];
          AddRefComputed(Struct^.Values[Slot]);
        end
        else if IsCssWide(Value, kwInherit) then
        begin
          if Parent <> nil then
            Struct^.Values[Slot] := Parent.Structs[Group]^.Values[Slot]
          else
            Struct^.Values[Slot] := FInitial[Group]^.Values[Slot];
          AddRefComputed(Struct^.Values[Slot]);
        end
        else if IsCssWide(Value, kwInitial) then
        begin
          Struct^.Values[Slot] := FInitial[Group]^.Values[Slot];
          AddRefComputed(Struct^.Values[Slot]);
        end
        else
          Struct^.Values[Slot] := ComputeValue(Id, Value, Context);
        if Id = cpLineHeight then
        begin
          LineHeightValue := Struct^.Values[Slot];
          if LineHeightValue.Kind = cvLength then
            Context.LineHeight := LineHeightValue.Number
          else if LineHeightValue.Kind = cvNumber then
            Context.LineHeight := LineHeightValue.Number * Context.FontSize;
        end;
      end;
      ApplyFixups(Struct, Context);
      FCache.Intern(Struct);
      Result.Structs[Group] := Struct;
    end;
    Result.BlockifiesChildren := ChildrenAreBlockified(Result, Context.ParentBlockifies);
  finally
    for Index := 0 to Resolved.Count - 1 do
      Resolved.Values[Index].Release;
  end;
end;

end.
