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
  Container queries (CSS Conditional 5): whether the @container rules
  around a style rule hold for an element.

  Each @container condition picks its query container among the
  element's ancestors (for a pseudo-element, its originating element
  and up): the nearest whose container-name has the rule's name, if it
  gives one, and whose container-type can answer the condition's size
  features (size for both axes, inline-size for the inline one; any
  element answers style() queries). The size is the container's content
  box from the host's last layout (the adapter's ContainerSize): before
  the first layout no size query holds, and the host styles again once
  sizes are known. Size features are those of media queries (width,
  height, aspect-ratio, orientation) plus inline-size and block-size,
  with em against the container's font size. style(--name: value)
  compares the container's custom property with the value's tokens,
  style(--name) asks whether it has one; scroll-state() and anything
  else unknown is false. Nested @container rules all have to hold.
}
unit Css.ContainerQueries;

{$mode objfpc}
{$H+}

interface

uses
  Css.Stylesheets, Css.MediaQueries, Css.ElementAdapter;

{ Whether Rule (an @container) and every @container around it hold for
  Element; FromElement says the element itself may be the container
  (for its pseudo-elements). }
function ContainerRulesHold(Rule: TCssContainerRule; Adapter: TCssElementAdapter; Element: TCssElement;
  FromElement: Boolean; const Environment: TCssMediaEnvironment): Boolean;
{ The nearest ancestor of Element (or Element itself when FromElement)
  that is a size container for the inline axis (BlockAxis False) or for
  both, with its content box size; False when there is none or it has
  not been laid out. For the cq* units. }
function FindSizeContainer(Adapter: TCssElementAdapter; Element: TCssElement; FromElement, BlockAxis: Boolean;
  out Width, Height: Double): Boolean;

implementation

uses
  SysUtils, Css.Atoms, Css.Keywords, Css.Tokens, Css.Tokenizer, Css.Values, Css.PropertyIds, Css.Serialization,
  Css.Declarations, Css.ComputedStyle;

type
  TQueryNeeds = record
    Size, BlockAxis: Boolean;
  end;

function IsStyleQuery(Condition: TCssMediaCondition): Boolean;
begin
  Result := (Condition.Kind = mcUnknown) and AsciiSameText(Copy(Condition.Text, 1, 6), 'style(');
end;

procedure CollectNeeds(Condition: TCssMediaCondition; var Needs: TQueryNeeds);
var
  Index: Integer;
begin
  case Condition.Kind of
    mcFeature:
      begin
        Needs.Size := True;
        if (Condition.Name = 'height') or (Condition.Name = 'block-size') or (Condition.Name = 'aspect-ratio') or
          (Condition.Name = 'orientation') then
          Needs.BlockAxis := True;
      end;
    mcAnd, mcOr, mcNot:
      for Index := 0 to High(Condition.Children) do
        CollectNeeds(Condition.Children[Index], Needs);
  end;
end;

function HasContainerName(Style: TCssComputedStyle; const Name: string): Boolean;
var
  Names: TCssValue;
  Index: Integer;
begin
  Result := False;
  Names := Style.Value(cpContainerName)^.Data;
  if Names = nil then
    Exit;
  if Names.Kind = vkCustomIdent then
    Exit(Names.Text = Name);
  if Names.Kind = vkList then
    for Index := 0 to Names.Count - 1 do
      if (Names.Items[Index].Kind = vkCustomIdent) and (Names.Items[Index].Text = Name) then
        Exit(True);
end;

function IsVertical(Style: TCssComputedStyle): Boolean;
begin
  Result := Style.Keyword(cpWritingMode) <> kwHorizontalTb;
end;

function CanAnswer(Style: TCssComputedStyle; const Needs: TQueryNeeds): Boolean;
var
  ContainerType: TCssKeyword;
begin
  if not Needs.Size then
    Exit(True);
  ContainerType := Style.Keyword(cpContainerType);
  Result := (ContainerType = kwSize) or ((ContainerType = kwInlineSize) and not Needs.BlockAxis);
end;

{ style(--name: value) or style(--name) against the container's custom
  properties. }
function EvaluateStyleQuery(const Text: string; Style: TCssComputedStyle): TCssTriState;
var
  Tokens: TCssTokenArray;
  Cursor, Value: TCssTokenCursor;
  Token: PCssToken;
  Name, Actual: string;
begin
  Result := tsFalse;
  Tokens := TokenizeCss(Copy(Text, 7, Length(Text) - 7));
  Cursor := TCssTokenCursor.Create(Tokens);
  Token := Cursor.NextNonWhitespace;
  if (Token^.Kind <> tkIdent) or (Copy(Token^.Text, 1, 2) <> '--') then
    Exit;
  Name := Token^.Text;
  Actual := Trim(Style.CustomProperty(Name));
  Cursor.SkipWhitespace;
  if Cursor.AtEnd then
  begin
    if Actual <> '' then
      Result := tsTrue;
    Exit;
  end;
  if Cursor.Next^.Kind <> tkColon then
    Exit;
  Value := TrimRange(Cursor);
  if Trim(SerializeTokens(Value)) = Actual then
    Result := tsTrue;
end;

function Evaluate(Condition: TCssMediaCondition; Style: TCssComputedStyle;
  const Environment: TCssMediaEnvironment): TCssTriState;
var
  Index: Integer;
  Child: TCssTriState;
begin
  case Condition.Kind of
    mcFeature: Result := EvaluateMediaCondition(Condition, Environment);
    mcNot:
      case Evaluate(Condition.Children[0], Style, Environment) of
        tsTrue: Result := tsFalse;
        tsFalse: Result := tsTrue;
      else
        Result := tsUnknown;
      end;
    mcAnd:
      begin
        Result := tsTrue;
        for Index := 0 to High(Condition.Children) do
        begin
          Child := Evaluate(Condition.Children[Index], Style, Environment);
          if Child = tsFalse then
            Exit(tsFalse);
          if Child = tsUnknown then
            Result := tsUnknown;
        end;
      end;
    mcOr:
      begin
        Result := tsFalse;
        for Index := 0 to High(Condition.Children) do
        begin
          Child := Evaluate(Condition.Children[Index], Style, Environment);
          if Child = tsTrue then
            Exit(tsTrue);
          if Child = tsUnknown then
            Result := tsUnknown;
        end;
      end;
  else
    if IsStyleQuery(Condition) then
      Result := EvaluateStyleQuery(Condition.Text, Style)
    else
      Result := tsUnknown;
  end;
end;

function RuleHolds(Rule: TCssContainerRule; Adapter: TCssElementAdapter; Element: TCssElement; FromElement: Boolean;
  const Environment: TCssMediaEnvironment): Boolean;
var
  Needs: TQueryNeeds;
  Candidate: TCssElement;
  Style: TCssComputedStyle;
  Width, Height: Double;
  Query: TCssMediaEnvironment;
begin
  Result := False;
  if Rule.Condition = nil then
    Exit;
  Needs := Default(TQueryNeeds);
  CollectNeeds(Rule.Condition, Needs);
  if FromElement then
    Candidate := Element
  else
    Candidate := Adapter.Parent(Element);
  while Candidate <> nil do
  begin
    Style := Adapter.ComputedStyleOf(Candidate);
    if (Style <> nil) and ((Rule.Name = '') or HasContainerName(Style, Rule.Name)) and CanAnswer(Style, Needs) then
    begin
      Query := Environment;
      Query.ForContainer := True;
      Query.FontSize := Style.FontSize;
      if Needs.Size then
      begin
        if not Adapter.ContainerSize(Candidate, Width, Height) then
          Exit;
        Query.Width := Width;
        Query.Height := Height;
        if IsVertical(Style) then
        begin
          Query.InlineSize := Height;
          Query.BlockSize := Width;
        end
        else
        begin
          Query.InlineSize := Width;
          Query.BlockSize := Height;
        end;
      end;
      Exit(Evaluate(Rule.Condition, Style, Query) = tsTrue);
    end;
    Candidate := Adapter.Parent(Candidate);
  end;
end;

function ContainerRulesHold(Rule: TCssContainerRule; Adapter: TCssElementAdapter; Element: TCssElement;
  FromElement: Boolean; const Environment: TCssMediaEnvironment): Boolean;
var
  Current: TCssRule;
begin
  Current := Rule;
  while Current <> nil do
  begin
    if (Current.Kind = rkContainer) and
      not RuleHolds(TCssContainerRule(Current), Adapter, Element, FromElement, Environment) then
      Exit(False);
    Current := Current.Parent;
  end;
  Result := True;
end;

function FindSizeContainer(Adapter: TCssElementAdapter; Element: TCssElement; FromElement, BlockAxis: Boolean;
  out Width, Height: Double): Boolean;
var
  Candidate: TCssElement;
  Style: TCssComputedStyle;
  Needs: TQueryNeeds;
begin
  Width := 0;
  Height := 0;
  Needs.Size := True;
  Needs.BlockAxis := BlockAxis;
  if FromElement then
    Candidate := Element
  else
    Candidate := Adapter.Parent(Element);
  while Candidate <> nil do
  begin
    Style := Adapter.ComputedStyleOf(Candidate);
    if (Style <> nil) and CanAnswer(Style, Needs) then
      Exit(Adapter.ContainerSize(Candidate, Width, Height));
    Candidate := Adapter.Parent(Candidate);
  end;
  Result := False;
end;

end.
