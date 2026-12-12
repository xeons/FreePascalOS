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
  Regular expressions: pattern text to a program for the backtracking
  matcher (Js.RegExpMatcher).

  Js.RegExpParser reads the pattern into a syntax tree (character
  classes through Js.RegExpClassParser, Unicode properties and case
  folding from Js.UnicodeProperties), Js.RegExpCodeGenerator turns the
  tree into the program (Js.RegExpProgram), and Js.RegExpStartFilter
  works out where a match can begin (the first characters, an anchor, a
  literal prefix) so that a search skips the positions where no match
  can start.
}
unit Js.RegExpCompiler;

{$mode objfpc}{$H+}

interface

uses
  Js.RegExpPatternReader,
  Js.RegExpProgram;

type
  ERegExpSyntax = Js.RegExpPatternReader.ERegExpSyntax;
  TRxProgram = Js.RegExpProgram.TRxProgram;

{ Compiles the pattern; raises ERegExpSyntax for a bad pattern. Unicode
  is the u flag (or v), UnicodeSets the v flag. }
function CompileRegExp(const Pattern: UnicodeString; IgnoreCase, Multiline, DotAll, Unicode: Boolean;
  UnicodeSets: Boolean = False): TRxProgram;
{ The early errors of a regular expression literal: raises ERegExpSyntax
  when the pattern is not valid. }
procedure ValidateRegExp(const Pattern: UnicodeString; IgnoreCase, Unicode: Boolean; UnicodeSets: Boolean = False);

implementation

uses
  Js.RegExpNodes,
  Js.RegExpParser,
  Js.RegExpCodeGenerator,
  Js.RegExpStartFilter;

function NewProgram(IgnoreCase, Multiline, DotAll, Unicode, UnicodeSets: Boolean): TRxProgram;
begin
  Result := TRxProgram.Create;
  Result.IgnoreCase := IgnoreCase;
  Result.Multiline := Multiline;
  Result.DotAll := DotAll;
  Result.Unicode := Unicode or UnicodeSets;
  Result.UnicodeSets := UnicodeSets;
end;

procedure CompileInto(const Pattern: UnicodeString; Target: TRxProgram);
var
  Parser: TRxParser;
  Root: TRxNode;
  Index: Integer;
begin
  Parser := TRxParser.Create(Pattern, Target);
  try
    Root := Parser.Parse;
  finally
    Parser.Free;
  end;
  try
    GenerateProgram(Root, Target);
  finally
    Root.Free;
  end;
  for Index := 0 to High(Target.Classes) do
    Target.Classes[Index].Prepare;
end;

function CompileRegExp(const Pattern: UnicodeString; IgnoreCase, Multiline, DotAll, Unicode: Boolean;
  UnicodeSets: Boolean): TRxProgram;
begin
  Result := NewProgram(IgnoreCase, Multiline, DotAll, Unicode, UnicodeSets);
  try
    CompileInto(Pattern, Result);
    ComputeStartFilter(Result);
  except
    Result.Free;
    raise;
  end;
end;

procedure ValidateRegExp(const Pattern: UnicodeString; IgnoreCase, Unicode: Boolean; UnicodeSets: Boolean);
var
  Target: TRxProgram;
begin
  Target := NewProgram(IgnoreCase, False, False, Unicode, UnicodeSets);
  try
    CompileInto(Pattern, Target);
  finally
    Target.Free;
  end;
end;

end.
