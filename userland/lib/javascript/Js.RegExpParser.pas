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
  Regular expressions: pattern text to a syntax tree (Js.RegExpNodes).

  The ECMAScript pattern grammar with its Annex B leniency when neither
  the u nor the v flag is set: alternatives, quantifiers (greedy and
  lazy, counted), groups (capturing, named, non-capturing, and the
  modifier groups (?ims-ims:...)), back references by number and name,
  character classes (Js.RegExpClassParser), the class and property
  escapes, assertions (^ $ \b \B), lookahead and lookbehind.

  Each node takes the i, m and s flags in force where it is, so that a
  modifier group changes them for its contents only. Classes are
  resolved to code point sets as they are read (closed under case where
  i is in force) and added to the program.
}
unit Js.RegExpParser;

{$mode objfpc}{$H+}

interface

uses
  Js.UnicodeRanges,
  Js.UnicodeProperties,
  Js.RegExpPatternReader,
  Js.RegExpClassParser,
  Js.RegExpNodes,
  Js.RegExpProgram;

type
  TRxPathStep = record
    Disjunction: Integer;
    Alternative: Integer;
  end;

  TRxNamedGroupPlace = record
    Name: UnicodeString;
    Path: array of TRxPathStep;
  end;

  TRxParser = class(TRxClassParser)
  private
    FProgram: TRxProgram;
    FGroupCount: Integer;
    FHasNamedGroups: Boolean;
    { Where the parser is: the alternative taken in each enclosing
      disjunction (numbered as met), for the named groups' duplicates. }
    FPath: array of TRxPathStep;
    FDisjunctionCount: Integer;
    FNamedGroups: array of TRxNamedGroupPlace;
    FReferencedNames: array of UnicodeString;
    procedure ScanGroups;
    procedure NoteGroupName(const Name: UnicodeString);
    function ParseDisjunction: TRxNode;
    function ParseAlternative: TRxNode;
    function ParseTerm: TRxNode;
    function ParseAtom: TRxNode;
    function ParseGroup: TRxNode;
    function ParseModifierGroup: TRxNode;
    function ParseAtomEscape: TRxNode;
    function ParseQuantifier(Atom: TRxNode): TRxNode;
    function IsBracedQuantifierAhead: Boolean;
    function CharacterNode(Code: LongWord): TRxNode;
    function ClassNode(const Contents: TRxClassContents): TRxNode;
  public
    constructor Create(const Pattern: UnicodeString; Target: TRxProgram);
    { The tree of the whole pattern (the caller frees it); raises
      ERegExpSyntax. }
    function Parse: TRxNode;
  end;

implementation

const
  MaximumRepeat = 1000000000;
  { How deep groups, lookarounds and modifiers nest: the parser, the code
    generator and the tree's freeing all recurse, so a deeper pattern is
    a syntax error rather than a stack overflow. }
  MaximumGroupNesting = 500;

constructor TRxParser.Create(const Pattern: UnicodeString; Target: TRxProgram);
begin
  inherited Create(Pattern, Target.Unicode, Target.UnicodeSets);
  FProgram := Target;
  FIgnoreCase := Target.IgnoreCase;
  FMultiline := Target.Multiline;
  FDotAll := Target.DotAll;
end;

{ Counts the capturing groups and notes whether any is named. }
procedure TRxParser.ScanGroups;
var
  Index, ClassDepth: Integer;
begin
  Index := 1;
  ClassDepth := 0;
  FGroupCount := 0;
  while Index <= Length(FPattern) do
  begin
    case FPattern[Index] of
      '\': Inc(Index);
      '[':
        if FUnicodeSets or (ClassDepth = 0) then
          Inc(ClassDepth);
      ']':
        if ClassDepth > 0 then
          Dec(ClassDepth);
      '(':
        if ClassDepth = 0 then
        begin
          if (Index < Length(FPattern)) and (FPattern[Index + 1] = '?') then
          begin
            if (Index + 3 <= Length(FPattern)) and (FPattern[Index + 2] = '<') and (FPattern[Index + 3] <> '=') and
              (FPattern[Index + 3] <> '!') then
            begin
              Inc(FGroupCount);
              FHasNamedGroups := True;
            end;
          end
          else
            Inc(FGroupCount);
        end;
    end;
    Inc(Index);
  end;
end;

function TRxParser.ParseDisjunction: TRxNode;
var
  Alternation: TRxNode;
  Depth: Integer;
begin
  Depth := Length(FPath);
  if Depth >= MaximumGroupNesting then
    Fail('too much nesting');
  SetLength(FPath, Depth + 1);
  FPath[Depth].Disjunction := FDisjunctionCount;
  FPath[Depth].Alternative := 0;
  Inc(FDisjunctionCount);
  Result := ParseAlternative;
  if Accept('|') then
  begin
    Alternation := NewNode(rnAlternation);
    Alternation.Add(Result);
    try
      repeat
        Inc(FPath[Depth].Alternative);
        Alternation.Add(ParseAlternative);
      until not Accept('|');
    except
      Alternation.Free;
      raise;
    end;
    Result := Alternation;
  end;
  SetLength(FPath, Depth);
end;

{ A group name may come again only in another alternative of a
  disjunction both are in (/(?<a>x)|(?<a>y)/): two groups of one name
  that can both match are an early error. }
procedure TRxParser.NoteGroupName(const Name: UnicodeString);
var
  Index, Step: Integer;
  Other: ^TRxNamedGroupPlace;
  Disjoint: Boolean;
begin
  for Index := 0 to High(FNamedGroups) do
  begin
    Other := @FNamedGroups[Index];
    if Other^.Name <> Name then
      Continue;
    { The first enclosing disjunction where the two paths part. }
    Disjoint := False;
    Step := 0;
    while (Step < Length(Other^.Path)) and (Step < Length(FPath)) do
    begin
      if Other^.Path[Step].Disjunction <> FPath[Step].Disjunction then
        Break;
      if Other^.Path[Step].Alternative <> FPath[Step].Alternative then
      begin
        Disjoint := True;
        Break;
      end;
      Inc(Step);
    end;
    if not Disjoint then
      Fail('Duplicate capture group name');
  end;
  SetLength(FNamedGroups, Length(FNamedGroups) + 1);
  FNamedGroups[High(FNamedGroups)].Name := Name;
  FNamedGroups[High(FNamedGroups)].Path := Copy(FPath);
end;

function TRxParser.ParseAlternative: TRxNode;
var
  Term: TRxNode;
begin
  Result := NewNode(rnSequence);
  try
    while not AtEnd and (FPattern[FPosition] <> '|') and (FPattern[FPosition] <> ')') do
    begin
      Term := ParseTerm;
      if Term <> nil then
        Result.Add(Term);
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TRxParser.ParseTerm: TRxNode;
var
  Look: TRxNode;
begin
  case FPattern[FPosition] of
    '^':
      begin
        Inc(FPosition);
        Result := NewNode(rnLineStart);
        Result.Multiline := FMultiline;
        Exit;
      end;
    '$':
      begin
        Inc(FPosition);
        Result := NewNode(rnLineEnd);
        Result.Multiline := FMultiline;
        Exit;
      end;
    '\':
      if (Peek(1) = Ord('b')) or (Peek(1) = Ord('B')) then
      begin
        Result := NewNode(rnWordBoundary);
        Result.Negated := Peek(1) = Ord('B');
        Result.IgnoreCase := FIgnoreCase;
        Inc(FPosition, 2);
        Exit;
      end;
    '(':
      if (Peek(1) = Ord('?')) and ((Peek(2) = Ord('=')) or (Peek(2) = Ord('!')) or
        ((Peek(2) = Ord('<')) and ((Peek(3) = Ord('=')) or (Peek(3) = Ord('!'))))) then
      begin
        Look := NewNode(rnLook);
        if Peek(2) = Ord('<') then
        begin
          if Peek(3) = Ord('=') then
            Look.LookKind := 2
          else
            Look.LookKind := 3;
          Inc(FPosition, 4);
        end
        else
        begin
          if Peek(2) = Ord('=') then
            Look.LookKind := 0
          else
            Look.LookKind := 1;
          Inc(FPosition, 3);
        end;
        try
          Look.Add(ParseDisjunction);
          if not Accept(')') then
            Fail('Unterminated group');
        except
          Look.Free;
          raise;
        end;
        { Annex B: a lookahead may be quantified without u or v. }
        if (Look.LookKind < 2) and not FUnicode and not AtEnd and (FPattern[FPosition] in ['*', '+', '?', '{']) then
          Exit(ParseQuantifier(Look));
        Exit(Look);
      end;
  end;
  Result := ParseQuantifier(ParseAtom);
end;

{ Whether a braced quantifier (n, n, or n,m in braces) starts here. }
function TRxParser.IsBracedQuantifierAhead: Boolean;
var
  Index: Integer;
  Digits: Boolean;
begin
  Index := FPosition + 1;
  Digits := False;
  while (Index <= Length(FPattern)) and (FPattern[Index] in ['0'..'9']) do
  begin
    Inc(Index);
    Digits := True;
  end;
  if not Digits then
    Exit(False);
  if (Index <= Length(FPattern)) and (FPattern[Index] = ',') then
  begin
    Inc(Index);
    while (Index <= Length(FPattern)) and (FPattern[Index] in ['0'..'9']) do
      Inc(Index);
  end;
  Result := (Index <= Length(FPattern)) and (FPattern[Index] = '}');
end;

function TRxParser.ParseQuantifier(Atom: TRxNode): TRxNode;
var
  Minimum, Maximum: Integer;
  Repeat_: TRxNode;
begin
  Result := Atom;
  if AtEnd or (Atom = nil) then
    Exit;
  case FPattern[FPosition] of
    '*':
      begin
        Minimum := 0;
        Maximum := -1;
        Inc(FPosition);
      end;
    '+':
      begin
        Minimum := 1;
        Maximum := -1;
        Inc(FPosition);
      end;
    '?':
      begin
        Minimum := 0;
        Maximum := 1;
        Inc(FPosition);
      end;
    '{':
      begin
        if not IsBracedQuantifierAhead then
        begin
          if FUnicode then
          begin
            Atom.Free;
            Fail('Incomplete quantifier');
          end;
          { Annex B: a brace that starts no quantifier is a character. }
          Exit;
        end;
        Inc(FPosition);
        ParseDecimal(Minimum);
        Maximum := Minimum;
        if Accept(',') then
          if not ParseDecimal(Maximum) then
            Maximum := -1;
        Accept('}');
        if (Maximum >= 0) and (Maximum < Minimum) then
        begin
          Atom.Free;
          Fail('numbers out of order in {} quantifier');
        end;
      end;
  else
    Exit;
  end;
  if (Atom.Kind in [rnLineStart, rnLineEnd, rnWordBoundary]) or ((Atom.Kind = rnLook) and (Atom.LookKind >= 2)) then
  begin
    Atom.Free;
    Fail('Nothing to repeat');
  end;
  if Minimum > MaximumRepeat then
    Minimum := MaximumRepeat;
  Repeat_ := NewNode(rnRepeat);
  Repeat_.Minimum := Minimum;
  Repeat_.Maximum := Maximum;
  Repeat_.Greedy := not Accept('?');
  Repeat_.Add(Atom);
  Result := Repeat_;
end;

function TRxParser.CharacterNode(Code: LongWord): TRxNode;
begin
  Result := NewNode(rnChar);
  Result.Code := Code;
  Result.IgnoreCase := FIgnoreCase;
end;

{ A class's node: one instruction for code points only; with strings
  (the v flag) an alternation of the strings, longest first, then the
  code points, then the empty string. }
function TRxParser.ClassNode(const Contents: TRxClassContents): TRxNode;
var
  Strings: TUnicodeStrings;
  Index, Position, Length_: Integer;
  Moving: UnicodeString;
  Sequence, Single: TRxNode;
  HasEmpty: Boolean;
  Code: LongWord;
begin
  if Length(Contents.Strings) = 0 then
  begin
    Result := NewNode(rnClass);
    Result.ClassIndex := FProgram.AddClass(Contents.Ranges);
    Exit;
  end;
  { Insertion sort by length in code points, longest first. }
  Strings := Copy(Contents.Strings);
  for Index := 1 to High(Strings) do
  begin
    Moving := Strings[Index];
    Length_ := CodePointLength(Moving);
    Position := Index;
    while (Position > 0) and (CodePointLength(Strings[Position - 1]) < Length_) do
    begin
      Strings[Position] := Strings[Position - 1];
      Dec(Position);
    end;
    Strings[Position] := Moving;
  end;
  Result := NewNode(rnAlternation);
  HasEmpty := False;
  for Index := 0 to High(Strings) do
  begin
    if Strings[Index] = '' then
    begin
      HasEmpty := True;
      Continue;
    end;
    Sequence := NewNode(rnSequence);
    Position := 1;
    while Position <= Length(Strings[Index]) do
    begin
      Code := Ord(Strings[Index][Position]);
      if (Code >= $D800) and (Code <= $DBFF) and (Position < Length(Strings[Index])) then
      begin
        Code := $10000 + ((Code - $D800) shl 10) + (Ord(Strings[Index][Position + 1]) - $DC00);
        Inc(Position);
      end;
      Inc(Position);
      Sequence.Add(CharacterNode(Code));
    end;
    Result.Add(Sequence);
  end;
  if Length(Contents.Ranges) > 0 then
  begin
    Single := NewNode(rnClass);
    Single.ClassIndex := FProgram.AddClass(Contents.Ranges);
    Result.Add(Single);
  end;
  if HasEmpty then
    Result.Add(NewNode(rnSequence));
end;

{ After (?: the i, m and s flags to add, then - and those to remove, then
  the colon and the group's contents. }
function TRxParser.ParseModifierGroup: TRxNode;
var
  Adding, Removing: string;
  SavedIgnoreCase, SavedMultiline, SavedDotAll: Boolean;
begin
  Adding := '';
  Removing := '';
  while (Peek = Ord('i')) or (Peek = Ord('m')) or (Peek = Ord('s')) do
  begin
    if Pos(Chr(Peek), Adding) > 0 then
      Fail('Repeated flag in modifiers');
    Adding := Adding + Chr(Peek);
    Inc(FPosition);
  end;
  if Accept('-') then
  begin
    while (Peek = Ord('i')) or (Peek = Ord('m')) or (Peek = Ord('s')) do
    begin
      if (Pos(Chr(Peek), Adding) > 0) or (Pos(Chr(Peek), Removing) > 0) then
        Fail('Repeated flag in modifiers');
      Removing := Removing + Chr(Peek);
      Inc(FPosition);
    end;
    if (Adding = '') and (Removing = '') then
      Fail('Invalid group');
  end;
  if not Accept(':') then
    Fail('Invalid group');
  SavedIgnoreCase := FIgnoreCase;
  SavedMultiline := FMultiline;
  SavedDotAll := FDotAll;
  if Pos('i', Adding) > 0 then
    FIgnoreCase := True;
  if Pos('m', Adding) > 0 then
    FMultiline := True;
  if Pos('s', Adding) > 0 then
    FDotAll := True;
  if Pos('i', Removing) > 0 then
    FIgnoreCase := False;
  if Pos('m', Removing) > 0 then
    FMultiline := False;
  if Pos('s', Removing) > 0 then
    FDotAll := False;
  Result := NewNode(rnGroup);
  try
    Result.Add(ParseDisjunction);
  except
    Result.Free;
    raise;
  end;
  FIgnoreCase := SavedIgnoreCase;
  FMultiline := SavedMultiline;
  FDotAll := SavedDotAll;
end;

{ After (: a group, up to and past its ). }
function TRxParser.ParseGroup: TRxNode;
var
  Name: UnicodeString;
begin
  if Accept('?') then
  begin
    if Accept(':') then
      Result := NewNode(rnGroup)
    else if Accept('<') then
    begin
      Name := ParseGroupName;
      NoteGroupName(Name);
      Result := NewNode(rnGroup);
      Inc(FProgram.GroupCount);
      Result.Group := FProgram.GroupCount;
      Result.Name := Name;
      SetLength(FProgram.GroupNames, Length(FProgram.GroupNames) + 1);
      FProgram.GroupNames[High(FProgram.GroupNames)].Name := Name;
      FProgram.GroupNames[High(FProgram.GroupNames)].Group := Result.Group;
    end
    else if (Peek = Ord('i')) or (Peek = Ord('m')) or (Peek = Ord('s')) or (Peek = Ord('-')) then
    begin
      Result := ParseModifierGroup;
      if not Accept(')') then
      begin
        Result.Free;
        Fail('Unterminated group');
      end;
      Exit;
    end
    else
    begin
      Fail('Invalid group');
      Result := nil;
    end;
  end
  else
  begin
    Result := NewNode(rnGroup);
    Inc(FProgram.GroupCount);
    Result.Group := FProgram.GroupCount;
  end;
  try
    Result.Add(ParseDisjunction);
    if not Accept(')') then
      Fail('Unterminated group');
  except
    Result.Free;
    raise;
  end;
end;

{ After the backslash of an atom. }
function TRxParser.ParseAtomEscape: TRxNode;
var
  Character: WideChar;
  Number, Saved: Integer;
  Code: LongWord;
  Contents: TRxClassContents;
begin
  if AtEnd then
    Fail('\ at end of pattern');
  Character := FPattern[FPosition];
  { Back references }
  if (Character >= '1') and (Character <= '9') then
  begin
    Saved := FPosition;
    ParseDecimal(Number);
    if Number <= FGroupCount then
    begin
      Result := NewNode(rnBackReference);
      Result.Group := Number;
      Result.IgnoreCase := FIgnoreCase;
      Exit;
    end;
    if FUnicode then
      Fail('Invalid escape');
    FPosition := Saved;
  end;
  if (Character = 'k') and (FUnicode or FHasNamedGroups) then
  begin
    Inc(FPosition);
    if not Accept('<') then
      Fail('Invalid named reference');
    Result := NewNode(rnNamedBackReference);
    Result.Name := ParseGroupName;
    Result.IgnoreCase := FIgnoreCase;
    SetLength(FReferencedNames, Length(FReferencedNames) + 1);
    FReferencedNames[High(FReferencedNames)] := Result.Name;
    Exit;
  end;
  if Character in ['d', 'D', 'w', 'W', 's', 'S'] then
  begin
    Inc(FPosition);
    Contents := Default(TRxClassContents);
    Contents.Ranges := CaseClosed(CharacterClassEscape(Character));
    Exit(ClassNode(Contents));
  end;
  if (Character in ['p', 'P']) and FUnicode then
  begin
    Inc(FPosition);
    Contents := PropertyEscape(Character = 'P');
    Contents.Ranges := CaseClosed(Contents.Ranges);
    Exit(ClassNode(Contents));
  end;
  ParseEscapeCode(False, Code);
  Result := CharacterNode(Code);
end;

function TRxParser.ParseAtom: TRxNode;
begin
  case FPattern[FPosition] of
    '.':
      begin
        Inc(FPosition);
        Result := NewNode(rnAny);
        Result.DotAll := FDotAll;
        Exit;
      end;
    '(':
      begin
        Inc(FPosition);
        Exit(ParseGroup);
      end;
    ')':
      Fail('Unmatched '')''');
    '[':
      begin
        Inc(FPosition);
        Exit(ClassNode(ParseClass));
      end;
    '*', '+', '?':
      Fail('Nothing to repeat');
    '{':
      if FUnicode then
        Fail('Lone quantifier brackets')
      else if IsBracedQuantifierAhead then
        Fail('Nothing to repeat');
    '}', ']':
      if FUnicode then
        Fail('Lone quantifier brackets');
    '\':
      begin
        Inc(FPosition);
        Exit(ParseAtomEscape);
      end;
  end;
  Result := CharacterNode(NextCodePoint);
end;

function TRxParser.Parse: TRxNode;
var
  Index: Integer;
begin
  ScanGroups;
  Result := ParseDisjunction;
  try
    if not AtEnd then
      Fail('Unmatched '')''');
    for Index := 0 to High(FReferencedNames) do
      if FProgram.GroupOf(FReferencedNames[Index]) < 0 then
        Fail('Invalid named capture referenced');
  except
    Result.Free;
    raise;
  end;
end;

end.
