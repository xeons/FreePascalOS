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
  The styles the layout derives for an anchored box (CSS Anchor
  Positioning 1).

  Its anchor() and anchor-size() values become lengths for the
  containing rectangle it is placed in (5.3, 6.2), or the property's
  initial value when an anchor is missing and there is no fallback
  (invalid at computed-value time); with a position-area its auto
  insets are 0 (3.1). A position-try fallback (4.1) is the element's
  style with a @position-try rule's insets, margins, sizes,
  self-alignment, position-anchor and position-area put in, then the
  try tactics applied: flip-block and flip-inline swap the two sides of
  an axis, flip-start swaps the axes (4.1.1).
}
unit Web.Layout.AnchorStyles;

{$mode objfpc}
{$H+}

interface

uses
  Css.Values, Css.ComputedStyle, Web.Layout.Boxes, Web.Layout.Anchors;

type
  TTryTactic = (ttFlipBlock, ttFlipInline, ttFlipStart);
  TTryTactics = array of TTryTactic;

{ Whether a style uses anything of anchor positioning. }
function UsesAnchorPositioning(Style: TCssComputedStyle): Boolean;
{ Style with its anchor functions resolved for Positioned placed in
  Containing (DefaultAnchor: position-anchor's), its auto insets 0 when
  HasArea; a new reference (Style itself when nothing changes). }
function ResolveAnchorFunctions(Style: TCssComputedStyle; Positioned, DefaultAnchor: TLayoutBox;
  const Containing: TContainingRectangle; HasArea: Boolean): TCssComputedStyle;
{ Base with the position-try properties of TryStyle; a new reference. }
function MergeTryStyle(Base, TryStyle: TCssComputedStyle): TCssComputedStyle;
{ Style with a position-area put in; a new reference. }
function WithPositionArea(Style: TCssComputedStyle; Area: TCssValue): TCssComputedStyle;
{ Style flipped by a try tactic; a new reference. }
function FlipStyle(Style: TCssComputedStyle; Tactic: TTryTactic): TCssComputedStyle;

implementation

uses
  Math, Css.Keywords, Css.PropertyIds, Css.Units, Css.Calc, Css.ComputedValues;

const
  InsetProperties: array[0..3] of TCssPropertyId = (cpTop, cpRight, cpBottom, cpLeft);
  AnchorSizedProperties: array[0..13] of TCssPropertyId = (cpTop, cpRight, cpBottom, cpLeft, cpWidth, cpHeight,
    cpMinWidth, cpMinHeight, cpMaxWidth, cpMaxHeight, cpMarginTop, cpMarginRight, cpMarginBottom, cpMarginLeft);
  TryProperties: array[0..17] of TCssPropertyId = (cpTop, cpRight, cpBottom, cpLeft, cpWidth, cpHeight,
    cpMinWidth, cpMinHeight, cpMaxWidth, cpMaxHeight, cpMarginTop, cpMarginRight, cpMarginBottom, cpMarginLeft,
    cpAlignSelf, cpJustifySelf, cpPositionAnchor, cpPositionArea);

type
  TResolveContext = record
    Positioned, DefaultAnchor: TLayoutBox;
    Containing: TContainingRectangle;
    Property_: TCssPropertyId;
    RightToLeft, SelfRightToLeft: Boolean;
    { The anchors found by name so far. }
    Names: array of string;
    Anchors: array of TLayoutBox;
  end;
  PResolveContext = ^TResolveContext;

function HasAnchorValue(Style: TCssComputedStyle; Id: TCssPropertyId): Boolean;
var
  Value: PCssComputedValue;
begin
  Value := Style.Value(Id);
  Result := (Value^.Kind = cvCalc) and (Value^.Data <> nil) and (Value^.Data.Calc <> nil) and
    Value^.Data.Calc.HasAnchor;
end;

function UsesAnchorPositioning(Style: TCssComputedStyle): Boolean;
var
  Index: Integer;
begin
  if (Style.Value(cpPositionArea)^.Kind = cvValue) or (Style.Value(cpPositionTryFallbacks)^.Kind = cvValue) or
    (Style.Value(cpPositionAnchor)^.Kind = cvValue) or (Style.Keyword(cpJustifySelf) = kwAnchorCenter) or
    (Style.Keyword(cpAlignSelf) = kwAnchorCenter) then
    Exit(True);
  for Index := 0 to High(AnchorSizedProperties) do
    if HasAnchorValue(Style, AnchorSizedProperties[Index]) then
      Exit(True);
  Result := False;
end;

function IsVerticalProperty(Id: TCssPropertyId): Boolean;
begin
  Result := Id in [cpTop, cpBottom, cpHeight, cpMinHeight, cpMaxHeight, cpMarginTop, cpMarginBottom];
end;

function AnchorFor(Context: PResolveContext; const Name: string): TLayoutBox;
var
  Index: Integer;
begin
  if Name = '' then
    Exit(Context^.DefaultAnchor);
  for Index := 0 to High(Context^.Names) do
    if Context^.Names[Index] = Name then
      Exit(Context^.Anchors[Index]);
  Result := FindAnchor(Context^.Positioned, Context^.Containing, Name);
  SetLength(Context^.Names, Length(Context^.Names) + 1);
  SetLength(Context^.Anchors, Length(Context^.Anchors) + 1);
  Context^.Names[High(Context^.Names)] := Name;
  Context^.Anchors[High(Context^.Anchors)] := Result;
end;

{ An anchor() side as a position along its axis, a fraction from the
  physical start (left or top); False when it is not of that axis. }
function SideFraction(Node: TCssCalcNode; Id: TCssPropertyId; RightToLeft, SelfRightToLeft: Boolean;
  out Fraction: Double): Boolean;
var
  Vertical, AtStartSide: Boolean;

  function Logical(IsStart, Reversed: Boolean): Double;
  begin
    if IsStart <> Reversed then
      Result := 0
    else
      Result := 1;
  end;

begin
  Result := True;
  Vertical := Id in [cpTop, cpBottom];
  AtStartSide := Id in [cpTop, cpLeft];
  case Node.AnchorSide of
    asInside:
      if AtStartSide then
        Fraction := 0
      else
        Fraction := 1;
    asOutside:
      if AtStartSide then
        Fraction := 1
      else
        Fraction := 0;
    asTop, asBottom:
      begin
        Result := Vertical;
        Fraction := Ord(Node.AnchorSide = asBottom);
      end;
    asLeft, asRight:
      begin
        Result := not Vertical;
        Fraction := Ord(Node.AnchorSide = asRight);
      end;
    asStart, asEnd:
      if Vertical then
        Fraction := Ord(Node.AnchorSide = asEnd)
      else
        Fraction := Logical(Node.AnchorSide = asStart, RightToLeft);
    asSelfStart, asSelfEnd:
      if Vertical then
        Fraction := Ord(Node.AnchorSide = asSelfEnd)
      else
        Fraction := Logical(Node.AnchorSide = asSelfStart, SelfRightToLeft);
    asCenter: Fraction := 0.5;
    asPercent:
      if Vertical or not RightToLeft then
        Fraction := Node.Value / 100
      else
        Fraction := 1 - Node.Value / 100;
  else
    Result := False;
  end;
end;

function ResolveAnchorNode(Node: TCssCalcNode; Data: Pointer; out Value: Double): Boolean;
var
  Context: PResolveContext;
  Anchor: TLayoutBox;
  Rectangle: TAnchorRectangle;
  Fraction, Position: Double;
  Vertical: Boolean;
begin
  Result := False;
  Value := 0;
  Context := PResolveContext(Data);
  Anchor := AnchorFor(Context, Node.AnchorName);
  if Anchor = nil then
    Exit;
  Rectangle := AnchorRectangle(Context^.Positioned, Anchor, Context^.Containing);
  if Node.Kind = ckAnchorSize then
  begin
    case Node.AnchorSide of
      asWidth, asInline, asSelfInline: Vertical := False;
      asHeight, asBlock, asSelfBlock: Vertical := True;
    else
      Vertical := IsVerticalProperty(Context^.Property_);
    end;
    if Vertical then
      Value := Rectangle.Height
    else
      Value := Rectangle.Width;
    Exit(True);
  end;
  { anchor() only in the insets. }
  if not (Context^.Property_ in [cpTop, cpRight, cpBottom, cpLeft]) then
    Exit;
  if not SideFraction(Node, Context^.Property_, Context^.RightToLeft, Context^.SelfRightToLeft, Fraction) then
    Exit;
  if Context^.Property_ in [cpTop, cpBottom] then
    Position := Rectangle.Top + Fraction * Rectangle.Height
  else
    Position := Rectangle.Left + Fraction * Rectangle.Width;
  case Context^.Property_ of
    cpTop, cpLeft: Value := Position;
    cpRight: Value := Context^.Containing.Width - Position;
    cpBottom: Value := Context^.Containing.Height - Position;
  end;
  Result := True;
end;

function ResolvePercentLeaf(Value: Double; UnitValue: TCssUnit; Data: Pointer): Double;
begin
  if UnitValue = cuPercent then
    Result := Value * PDouble(Data)^ / 100
  else
    Result := Value * CanonicalFactor(UnitValue);
end;

{ The value a property takes when its anchor functions fail. }
function InitialOf(Id: TCssPropertyId): TCssComputedValue;
begin
  case Id of
    cpMaxWidth, cpMaxHeight: Result := ComputedKeyword(kwNone);
    cpMarginTop, cpMarginRight, cpMarginBottom, cpMarginLeft: Result := ComputedLength(0);
  else
    Result := ComputedKeyword(kwAuto);
  end;
end;

procedure PutValue(Style: TCssComputedStyle; Id: TCssPropertyId; Value: TCssComputedValue);
begin
  Style.SetValue(Id, Value);
  ReleaseComputed(Value);
end;

function ResolveAnchorFunctions(Style: TCssComputedStyle; Positioned, DefaultAnchor: TLayoutBox;
  const Containing: TContainingRectangle; HasArea: Boolean): TCssComputedStyle;
var
  Context: TResolveContext;
  Index: Integer;
  Id: TCssPropertyId;
  Basis, Length_: Double;
  SavedResolver: TCssAnchorResolver;
  SavedData: Pointer;
  SavedFailed: Boolean;
  Derived: TCssComputedStyle;

  procedure EnsureDerived;
  begin
    if Derived = nil then
      Derived := Style.Derive;
  end;

begin
  Derived := nil;
  Context := Default(TResolveContext);
  Context.Positioned := Positioned;
  Context.DefaultAnchor := DefaultAnchor;
  Context.Containing := Containing;
  Context.RightToLeft := (Containing.Container <> nil) and (Containing.Container.Style.Keyword(cpDirection) = kwRtl);
  Context.SelfRightToLeft := Style.Keyword(cpDirection) = kwRtl;
  SavedResolver := AnchorResolver;
  SavedData := AnchorResolverData;
  SavedFailed := AnchorEvaluationFailed;
  AnchorResolver := @ResolveAnchorNode;
  AnchorResolverData := @Context;
  try
    for Index := 0 to High(AnchorSizedProperties) do
    begin
      Id := AnchorSizedProperties[Index];
      if not HasAnchorValue(Style, Id) then
        Continue;
      Context.Property_ := Id;
      if IsVerticalProperty(Id) and not (Id in [cpMarginTop, cpMarginBottom]) then
        Basis := Containing.Height
      else
        Basis := Containing.Width;
      AnchorEvaluationFailed := False;
      Length_ := EvaluateCalc(Style.Value(Id)^.Data.Calc, @ResolvePercentLeaf, @Basis);
      EnsureDerived;
      if AnchorEvaluationFailed then
        PutValue(Derived, Id, InitialOf(Id))
      else
      begin
        if Id in [cpWidth, cpHeight, cpMinWidth, cpMinHeight, cpMaxWidth, cpMaxHeight] then
          Length_ := Max(0, Length_);
        PutValue(Derived, Id, ComputedLength(Length_));
      end;
    end;
  finally
    AnchorResolver := SavedResolver;
    AnchorResolverData := SavedData;
    AnchorEvaluationFailed := SavedFailed;
  end;
  if HasArea then
    for Index := 0 to High(InsetProperties) do
    begin
      EnsureDerived;
      if IsComputedKeyword(Derived.Value(InsetProperties[Index])^, kwAuto) then
        PutValue(Derived, InsetProperties[Index], ComputedLength(0));
    end;
  if Derived <> nil then
    Result := Derived
  else
    Result := Style.AddRef;
end;

function MergeTryStyle(Base, TryStyle: TCssComputedStyle): TCssComputedStyle;
var
  Index: Integer;
begin
  Result := Base.Derive;
  for Index := 0 to High(TryProperties) do
    if not SameComputed(Base.Value(TryProperties[Index])^, TryStyle.Value(TryProperties[Index])^) then
      Result.SetValue(TryProperties[Index], TryStyle.Value(TryProperties[Index])^);
end;

function WithPositionArea(Style: TCssComputedStyle; Area: TCssValue): TCssComputedStyle;
begin
  Result := Style.Derive;
  PutValue(Result, cpPositionArea, ComputedTree(Area.AddRef));
end;

{ ---- try tactics ---- }

type
  TSideMap = array[TCssAnchorSide] of TCssAnchorSide;

function IdentitySides: TSideMap;
var
  Side: TCssAnchorSide;
begin
  for Side := Low(TCssAnchorSide) to High(TCssAnchorSide) do
    Result[Side] := Side;
end;

procedure MapNode(Node: TCssCalcNode; const Sides: TSideMap; MirrorPercent: Boolean);
var
  Index: Integer;
begin
  if Node.Kind in [ckAnchor, ckAnchorSize] then
  begin
    Node.AnchorSide := Sides[Node.AnchorSide];
    if MirrorPercent and (Node.Kind = ckAnchor) and (Node.AnchorSide = asPercent) then
      Node.Value := 100 - Node.Value;
  end;
  for Index := 0 to High(Node.Children) do
    MapNode(Node.Children[Index], Sides, MirrorPercent);
end;

{ The value with its anchor functions' sides mapped (a new reference). }
function MappedValue(const Value: TCssComputedValue; const Sides: TSideMap; MirrorPercent: Boolean): TCssComputedValue;
var
  Node: TCssCalcNode;
begin
  if (Value.Kind = cvCalc) and (Value.Data <> nil) and (Value.Data.Calc <> nil) and Value.Data.Calc.HasAnchor then
  begin
    Node := Value.Data.Calc.Clone;
    MapNode(Node, Sides, MirrorPercent);
    Result := ComputedCalc(NewCalc(Node));
  end
  else
  begin
    Result := Value;
    AddRefComputed(Result);
  end;
end;

function FlippedAlignment(const Value: TCssComputedValue): TCssComputedValue;
begin
  case KeywordOfComputed(Value) of
    kwStart: Result := ComputedKeyword(kwEnd);
    kwEnd: Result := ComputedKeyword(kwStart);
    kwSelfStart: Result := ComputedKeyword(kwSelfEnd);
    kwSelfEnd: Result := ComputedKeyword(kwSelfStart);
    kwFlexStart: Result := ComputedKeyword(kwFlexEnd);
    kwFlexEnd: Result := ComputedKeyword(kwFlexStart);
    kwLeft: Result := ComputedKeyword(kwRight);
    kwRight: Result := ComputedKeyword(kwLeft);
  else
    begin
      Result := Value;
      AddRefComputed(Result);
    end;
  end;
end;

{ Swaps two properties' values, their anchor sides mapped. }
procedure SwapValues(Style, Source: TCssComputedStyle; First, Second: TCssPropertyId; const Sides: TSideMap;
  MirrorPercent: Boolean);
begin
  PutValue(Style, First, MappedValue(Source.Value(Second)^, Sides, MirrorPercent));
  PutValue(Style, Second, MappedValue(Source.Value(First)^, Sides, MirrorPercent));
end;

function FlipStyle(Style: TCssComputedStyle; Tactic: TTryTactic): TCssComputedStyle;
var
  Sides: TSideMap;
begin
  Result := Style.Derive;
  Sides := IdentitySides;
  case Tactic of
    ttFlipBlock:
      begin
        Sides[asTop] := asBottom;
        Sides[asBottom] := asTop;
        Sides[asStart] := asEnd;
        Sides[asEnd] := asStart;
        Sides[asSelfStart] := asSelfEnd;
        Sides[asSelfEnd] := asSelfStart;
        SwapValues(Result, Style, cpTop, cpBottom, Sides, True);
        SwapValues(Result, Style, cpMarginTop, cpMarginBottom, IdentitySides, False);
        PutValue(Result, cpAlignSelf, FlippedAlignment(Style.Value(cpAlignSelf)^));
      end;
    ttFlipInline:
      begin
        Sides[asLeft] := asRight;
        Sides[asRight] := asLeft;
        Sides[asStart] := asEnd;
        Sides[asEnd] := asStart;
        Sides[asSelfStart] := asSelfEnd;
        Sides[asSelfEnd] := asSelfStart;
        SwapValues(Result, Style, cpLeft, cpRight, Sides, True);
        SwapValues(Result, Style, cpMarginLeft, cpMarginRight, IdentitySides, False);
        PutValue(Result, cpJustifySelf, FlippedAlignment(Style.Value(cpJustifySelf)^));
      end;
    ttFlipStart:
      begin
        Sides[asTop] := asLeft;
        Sides[asLeft] := asTop;
        Sides[asBottom] := asRight;
        Sides[asRight] := asBottom;
        Sides[asWidth] := asHeight;
        Sides[asHeight] := asWidth;
        Sides[asBlock] := asInline;
        Sides[asInline] := asBlock;
        Sides[asSelfBlock] := asSelfInline;
        Sides[asSelfInline] := asSelfBlock;
        SwapValues(Result, Style, cpTop, cpLeft, Sides, False);
        SwapValues(Result, Style, cpBottom, cpRight, Sides, False);
        SwapValues(Result, Style, cpMarginTop, cpMarginLeft, Sides, False);
        SwapValues(Result, Style, cpMarginBottom, cpMarginRight, Sides, False);
        SwapValues(Result, Style, cpWidth, cpHeight, Sides, False);
        SwapValues(Result, Style, cpMinWidth, cpMinHeight, Sides, False);
        SwapValues(Result, Style, cpMaxWidth, cpMaxHeight, Sides, False);
        SwapValues(Result, Style, cpAlignSelf, cpJustifySelf, IdentitySides, False);
      end;
  end;
end;

end.
