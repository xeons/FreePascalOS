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
  CSS counters and generated text.

  One walk over the box tree in tree order applies counter-reset,
  counter-set and counter-increment (and the list-item counter's own
  increment on list items), with CSS Lists 3 scoping: a counter made by
  an element lives for its following siblings and their descendants.
  On the way it writes the text of the generated content boxes:
  ::before and ::after content (strings, counter(), counters(), attr(),
  the quotes) and the list markers (the ::marker content, else the
  list-style-type with its suffix). Counter styles are the predefined
  ones of CSS Counter Styles 3 that lists use.
}
unit Web.Layout.Counters;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Css.Keywords, Css.CounterStyles;

{ Applies the counters and fills in the generated text of Root's tree;
  Lookup finds the document's @counter-style rules. }
procedure ResolveGeneratedContent(Root: TLayoutBox; Lookup: TCssCounterStyleLookup = nil);
{ A counter value in a counter style (decimal, lower-roman, disc ...). }
function FormatCounter(Value: Integer; Style: TCssKeyword): string;
{ The text of a list marker for a value and list-style-type. }
function MarkerText(Value: Integer; Style: TCssKeyword): string;

implementation

uses
  SysUtils, Web.Dom, Css.ComputedStyle, Css.ComputedValues, Css.Values, Css.PropertyIds;

type
  TCounterInstance = record
    Name: string;
    Value: Integer;
    Owner: TLayoutBox;
  end;

  TCounterState = record
    Counters: array of TCounterInstance;
    Count: Integer;
    QuoteDepth: Integer;
    Lookup: TCssCounterStyleLookup;
  end;

function FormatCounter(Value: Integer; Style: TCssKeyword): string;
begin
  Result := PredefinedCounterText(Value, Style);
end;

function MarkerText(Value: Integer; Style: TCssKeyword): string;
begin
  Result := CounterMarkerText(Value, KeywordName(Style), nil);
end;

function FindCounter(var State: TCounterState; const Name: string): Integer;
var
  Index: Integer;
begin
  Index := State.Count - 1;
  while Index >= 0 do
  begin
    if State.Counters[Index].Name = Name then
      Exit(Index);
    Dec(Index);
  end;
  Result := -1;
end;

procedure PushCounter(var State: TCounterState; const Name: string; Value: Integer; Owner: TLayoutBox);
begin
  if State.Count >= Length(State.Counters) then
    SetLength(State.Counters, State.Count * 2 + 8);
  State.Counters[State.Count].Name := Name;
  State.Counters[State.Count].Value := Value;
  State.Counters[State.Count].Owner := Owner;
  Inc(State.Count);
end;

procedure PopCounters(var State: TCounterState; Owner: TLayoutBox);
begin
  while (State.Count > 0) and (State.Counters[State.Count - 1].Owner = Owner) do
  begin
    State.Counters[State.Count - 1].Name := '';
    Dec(State.Count);
  end;
end;

{ Calls back for each (name, value) pair of a counter property. }
type
  TCounterAction = (caReset, caSet, caIncrement);

function CounterListMentions(List: PCssComputedValue; const Name: string): Boolean;
var
  Index: Integer;
  Item: TCssValue;
begin
  Result := False;
  if (List^.Kind <> cvValue) or (List^.Data = nil) then
    Exit;
  for Index := 0 to List^.Data.Count - 1 do
  begin
    Item := List^.Data.Items[Index];
    if (Item.Kind = vkList) and (Item.Count > 0) and (Item.Items[0].Text = Name) then
      Exit(True);
    if (Item.Kind = vkCustomIdent) and (Item.Text = Name) then
      Exit(True);
  end;
end;

procedure ApplyCounterProperty(var State: TCounterState; List: PCssComputedValue; Action: TCounterAction;
  Owner: TLayoutBox);
var
  Index, Found, Amount: Integer;
  Item: TCssValue;
  Name: string;
begin
  if (List^.Kind <> cvValue) or (List^.Data = nil) then
    Exit;
  for Index := 0 to List^.Data.Count - 1 do
  begin
    Item := List^.Data.Items[Index];
    if Item.Kind = vkList then
    begin
      if Item.Count = 0 then
        Continue;
      Name := Item.Items[0].Text;
      if Item.Count > 1 then
        Amount := Round(Item.Items[1].Number)
      else if Action = caIncrement then
        Amount := 1
      else
        Amount := 0;
    end
    else
    begin
      Name := Item.Text;
      if Action = caIncrement then
        Amount := 1
      else
        Amount := 0;
    end;
    if Name = '' then
      Continue;
    case Action of
      caReset:
        PushCounter(State, Name, Amount, Owner);
      caSet:
        begin
          Found := FindCounter(State, Name);
          if Found < 0 then
            PushCounter(State, Name, Amount, Owner)
          else
            State.Counters[Found].Value := Amount;
        end;
      caIncrement:
        begin
          Found := FindCounter(State, Name);
          if Found < 0 then
            PushCounter(State, Name, Amount, Owner)
          else
            Inc(State.Counters[Found].Value, Amount);
        end;
    end;
  end;
end;

procedure ApplyCounters(var State: TCounterState; Box: TLayoutBox; Style: TCssComputedStyle);
var
  Increment: PCssComputedValue;
  Found: Integer;
begin
  ApplyCounterProperty(State, Style.Value(cpCounterReset), caReset, Box.Parent);
  Increment := Style.Value(cpCounterIncrement);
  if (bfListItem in Box.Flags) and not CounterListMentions(Increment, 'list-item') then
  begin
    Found := FindCounter(State, 'list-item');
    if Found < 0 then
      PushCounter(State, 'list-item', 1, Box.Parent)
    else
      Inc(State.Counters[Found].Value);
  end;
  ApplyCounterProperty(State, Increment, caIncrement, Box.Parent);
  ApplyCounterProperty(State, Style.Value(cpCounterSet), caSet, Box.Parent);
end;

function CounterValue(var State: TCounterState; const Name: string; Owner: TLayoutBox): Integer;
var
  Found: Integer;
begin
  Found := FindCounter(State, Name);
  if Found < 0 then
  begin
    PushCounter(State, Name, 0, Owner);
    Exit(0);
  end;
  Result := State.Counters[Found].Value;
end;

{ The counter style a value names (a predefined keyword or an author
  style's name). }
function StyleNameOf(Value: TCssValue): string;
begin
  Result := 'decimal';
  if (Value <> nil) and (Value.Kind = vkKeyword) then
    Result := KeywordName(Value.Keyword)
  else if (Value <> nil) and (Value.Kind = vkCustomIdent) then
    Result := Value.Text;
end;

function QuoteText(Style: TCssComputedStyle; Depth: Integer; Open: Boolean): string;
var
  Quotes: PCssComputedValue;
  Pairs, Index: Integer;
begin
  Quotes := Style.Value(cpQuotes);
  if (Quotes^.Kind = cvValue) and (Quotes^.Data <> nil) and (Quotes^.Data.Count >= 2) then
  begin
    Pairs := Quotes^.Data.Count div 2;
    Index := Depth;
    if Index >= Pairs then
      Index := Pairs - 1;
    if Open then
      Result := Quotes^.Data.Items[Index * 2].Text
    else
      Result := Quotes^.Data.Items[Index * 2 + 1].Text;
    Exit;
  end;
  if (Quotes^.Kind = cvKeyword) and (TCssKeyword(Quotes^.Keyword) = kwNone) then
    Exit('');
  if Depth = 0 then
  begin
    if Open then
      Result := #$E2#$80#$9C
    else
      Result := #$E2#$80#$9D;
  end
  else if Open then
    Result := #$E2#$80#$98
  else
    Result := #$E2#$80#$99;
end;

function ContentText(var State: TCounterState; Style: TCssComputedStyle; Element: TNode;
  Owner: TLayoutBox): string;
var
  Content: PCssComputedValue;
  Items: TCssValue;
  Index, Instance: Integer;
  Item: TCssValue;
  Name, Separator, Piece: string;
  CounterStyle: string;
begin
  Result := '';
  Content := Style.Value(cpContent);
  if (Content^.Kind <> cvValue) or (Content^.Data = nil) then
    Exit;
  Items := Content^.Data;
  { content: a / "alt": only the part before the slash. }
  if (Items.Kind = vkList) and (Items.Separator = lsSlash) and (Items.Count > 0) then
    Items := Items.Items[0];
  for Index := 0 to Items.Count - 1 do
  begin
    if Items.Kind = vkList then
      Item := Items.Items[Index]
    else
      Item := Items;
    case Item.Kind of
      vkString:
        Result := Result + Item.Text;
      vkKeyword:
        case Item.Keyword of
          kwOpenQuote:
            begin
              Result := Result + QuoteText(Style, State.QuoteDepth, True);
              Inc(State.QuoteDepth);
            end;
          kwCloseQuote:
            begin
              if State.QuoteDepth > 0 then
                Dec(State.QuoteDepth);
              Result := Result + QuoteText(Style, State.QuoteDepth, False);
            end;
          kwNoOpenQuote:
            Inc(State.QuoteDepth);
          kwNoCloseQuote:
            if State.QuoteDepth > 0 then
              Dec(State.QuoteDepth);
        end;
      vkFunction:
        if (Item.Text = 'counter') and (Item.Count >= 1) then
        begin
          CounterStyle := 'decimal';
          if Item.Count >= 2 then
            CounterStyle := StyleNameOf(Item.Items[1]);
          Result := Result + CounterText(CounterValue(State, Item.Items[0].Text, Owner), CounterStyle, State.Lookup);
        end
        else if (Item.Text = 'counters') and (Item.Count >= 2) then
        begin
          Name := Item.Items[0].Text;
          Separator := Item.Items[1].Text;
          CounterStyle := 'decimal';
          if Item.Count >= 3 then
            CounterStyle := StyleNameOf(Item.Items[2]);
          Piece := '';
          for Instance := 0 to State.Count - 1 do
            if State.Counters[Instance].Name = Name then
            begin
              if Piece <> '' then
                Piece := Piece + Separator;
              Piece := Piece + CounterText(State.Counters[Instance].Value, CounterStyle, State.Lookup);
            end;
          if Piece = '' then
            Piece := CounterText(CounterValue(State, Name, Owner), CounterStyle, State.Lookup);
          Result := Result + Piece;
        end
        else if (Item.Text = 'attr') and (Item.Count >= 1) and (Element <> nil) and Element.IsElement then
          Result := Result + TElement(Element).GetAttribute(Item.Items[0].Text);
    end;
    if Items.Kind <> vkList then
      Break;
  end;
end;

function ListMarkerText(var State: TCounterState; Box: TLayoutBox): string;
var
  ListItem: TLayoutBox;
  TypeValue: PCssComputedValue;
  Content: PCssComputedValue;
  Name: string;
begin
  Content := Box.Style.Value(cpContent);
  if Content^.Kind = cvValue then
    Exit(ContentText(State, Box.Style, Box.Node, Box.Parent));
  ListItem := Box.Parent;
  TypeValue := ListItem.Style.Value(cpListStyleType);
  if (TypeValue^.Kind = cvValue) and (TypeValue^.Data <> nil) and (TypeValue^.Data.Kind = vkString) then
    Exit(TypeValue^.Data.Text);
  if TypeValue^.Kind = cvKeyword then
    Name := KeywordName(ListItem.Style.Keyword(cpListStyleType))
  else if (TypeValue^.Kind = cvValue) and (TypeValue^.Data <> nil) then
    Name := StyleNameOf(TypeValue^.Data)
  else
    Name := 'decimal';
  Result := CounterMarkerText(CounterValue(State, 'list-item', ListItem.Parent), Name, State.Lookup);
end;

procedure SetGeneratedText(Box: TLayoutBox; const Text: string);
var
  Child: TLayoutBox;
begin
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if (Child is TTextBox) and TTextBox(Child).IsGenerated then
    begin
      if TTextBox(Child).GeneratedText <> Text then
      begin
        TTextBox(Child).GeneratedText := Text;
        Child.MarkNeedsLayout;
      end;
      Exit;
    end;
    Child := Child.NextSibling;
  end;
end;

function IsEmptyList(List: PCssComputedValue): Boolean;
begin
  Result := (List^.Kind <> cvValue) or (List^.Data = nil) or (List^.Data.Count = 0);
end;

{ Whether an element's principal box leaves the counters alone. }
function TouchesNoCounter(Box: TLayoutBox): Boolean;
begin
  Result := not (bfListItem in Box.Flags) and IsEmptyList(Box.Style.Value(cpCounterReset)) and
    IsEmptyList(Box.Style.Value(cpCounterIncrement)) and IsEmptyList(Box.Style.Value(cpCounterSet));
end;

{ Applies Box's counters and fills in its generated text, then its
  children's; a subtree found free of both is passed by the next time
  (bfCounterFree) until something in it changes. }
procedure WalkBox(var State: TCounterState; Box: TLayoutBox);
var
  Child: TLayoutBox;
  IsPrincipal, Free: Boolean;
begin
  if bfCounterFree in Box.Flags then
    Exit;
  IsPrincipal := (Box.Node <> nil) and Box.Node.IsElement and
    ([bfBefore, bfAfter, bfMarker, bfAnonymous] * Box.Flags = []);
  Free := [bfBefore, bfAfter, bfMarker] * Box.Flags = [];
  if IsPrincipal then
  begin
    ApplyCounters(State, Box, Box.Style);
    Free := TouchesNoCounter(Box);
  end
  else if ([bfBefore, bfAfter] * Box.Flags <> []) then
  begin
    ApplyCounters(State, Box, Box.Style);
    SetGeneratedText(Box, ContentText(State, Box.Style, Box.Node, Box.Parent));
  end
  else if bfMarker in Box.Flags then
    SetGeneratedText(Box, ListMarkerText(State, Box));
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    WalkBox(State, Child);
    if not (bfCounterFree in Child.Flags) then
      Free := False;
    Child := Child.NextSibling;
  end;
  PopCounters(State, Box);
  if Free then
    Include(Box.Flags, bfCounterFree);
end;

procedure ResolveGeneratedContent(Root: TLayoutBox; Lookup: TCssCounterStyleLookup);
var
  State: TCounterState;
begin
  State.Lookup := Lookup;
  State.Counters := nil;
  State.Count := 0;
  State.QuoteDepth := 0;
  WalkBox(State, Root);
end;

end.
