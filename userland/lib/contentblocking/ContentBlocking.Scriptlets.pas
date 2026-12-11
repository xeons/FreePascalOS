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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (arglist-parser.js, scriptlet-filtering.js,
  make-scriptlets.js, scriptlet*.template.js).
}

{
  Scriptlet injection ("example.com##+js(set-constant, ads, false)"):
  the arguments split as uBO splits them (quotes ' " `, "\," escapes),
  the scriptlet found by its name or an alias, and one script made of
  every call of the page: uBO's wrapper with "scriptletGlobals", the
  functions the scriptlets need (each once), then the calls, each in
  its own try. The page runs it before any script of its own.

  A scriptlet that requires trust ("trusted-...", and the few resources
  uBO marks) runs only when its filter came from a trusted list.
}
unit ContentBlocking.Scriptlets;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.ImageFormat,
  ContentBlocking.Resources;

type
  TScriptletCall = record
    Body: string;
    Trusted: Boolean;
  end;
  TScriptletCalls = array of TScriptletCall;
  { Where a scriptlet runs: the page's own realm, or the isolated world
    uBO registers some for (world: 'ISOLATED'). }
  TScriptletWorld = (ScriptletWorldMain, ScriptletWorldIsolated);

{ uBO's ArglistParser over a "+js()" body: the scriptlet's name (without
  ".js") first, then its arguments. }
function ParseScriptletArguments(const Body: string): TCosmeticStringList;
{ The script running those of Calls that run in World; '' when none of
  them can run. }
function AssembleScriptlets(Catalog: TResourceCatalog; const Calls: TScriptletCalls;
  World: TScriptletWorld = ScriptletWorldMain): string;
{ The world a scriptlet resource runs in. }
function ScriptletWorldOf(Catalog: TResourceCatalog; Scriptlet: Integer): TScriptletWorld;
{ Text as a JavaScript string literal. }
function JsStringLiteral(const Text: string): string;

implementation

function IsSpace(C: Char): Boolean; inline;
begin
  Result := C in [' ', #9, #10, #11, #12, #13];
end;

{ Whether the backslashes just before Position (1-based, exclusive) are
  odd in number. }
function OddEscapesBefore(const Text: string; Position: Integer): Boolean;
var
  Count: Integer;
begin
  Count := 0;
  while (Position - 1 - Count >= 1) and (Text[Position - 1 - Count] = '\') do
    Inc(Count);
  Result := Odd(Count);
end;

{ The next Separator at or after From not escaped; Length + 1 when none.
  Transformed: an escaped one was passed over. }
function NextSeparator(const Text: string; From: Integer; Separator: Char; out Transformed: Boolean): Integer;
begin
  Transformed := False;
  Result := From;
  while Result <= Length(Text) do
  begin
    if Text[Result] = Separator then
    begin
      if not OddEscapesBefore(Text, Result) then
        Exit;
      Transformed := True;
    end;
    Inc(Result);
  end;
end;

{ uBO's normalizeArg: one backslash less before each escaped Separator. }
function NormalizeArgument(const Text: string; Separator: Char): string;
var
  Index: Integer;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    if (Text[Index] = '\') and (Index < Length(Text)) and (Text[Index + 1] = Separator) and
      OddEscapesBefore(Text, Index + 1) then
    begin
      Result := Result + Separator;
      Inc(Index, 2);
      Continue;
    end;
    Result := Result + Text[Index];
    Inc(Index);
  end;
end;

{ One argument from Start: its text, and where the next one starts. }
function NextArgument(const Text: string; Start: Integer; out Next: Integer): string;
var
  QuoteStart, ArgumentEnd, SeparatorEnd: Integer;
  Quote: Char;
  Transformed: Boolean;
begin
  QuoteStart := Start;
  while (QuoteStart <= Length(Text)) and IsSpace(Text[QuoteStart]) do
    Inc(QuoteStart);
  if (QuoteStart <= Length(Text)) and (Text[QuoteStart] in ['"', '''', '`']) then
  begin
    Quote := Text[QuoteStart];
    ArgumentEnd := NextSeparator(Text, QuoteStart + 1, Quote, Transformed);
    if ArgumentEnd <= Length(Text) then
    begin
      SeparatorEnd := ArgumentEnd + 1;
      while (SeparatorEnd <= Length(Text)) and IsSpace(Text[SeparatorEnd]) do
        Inc(SeparatorEnd);
      if (SeparatorEnd > Length(Text)) or (Text[SeparatorEnd] = ',') then
      begin
        Result := Copy(Text, QuoteStart + 1, ArgumentEnd - QuoteStart - 1);
        if Transformed then
          Result := NormalizeArgument(Result, Quote);
        Next := SeparatorEnd + 1;
        Exit;
      end;
    end;
  end;
  ArgumentEnd := NextSeparator(Text, QuoteStart, ',', Transformed);
  Next := ArgumentEnd + 1;
  while (ArgumentEnd > QuoteStart) and IsSpace(Text[ArgumentEnd - 1]) do
    Dec(ArgumentEnd);
  Result := Copy(Text, QuoteStart, ArgumentEnd - QuoteStart);
  if Transformed then
    Result := NormalizeArgument(Result, ',');
end;

function ParseScriptletArguments(const Body: string): TCosmeticStringList;
var
  Position, Next: Integer;
  Argument: string;
begin
  Result := nil;
  Position := 1;
  while Position <= Length(Body) do
  begin
    Argument := NextArgument(Body, Position, Next);
    if (Result = nil) and (Copy(Argument, Length(Argument) - 2, 3) = '.js') then
      SetLength(Argument, Length(Argument) - 3);
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Argument;
    Position := Next;
  end;
end;

function JsStringLiteral(const Text: string): string;
var
  Index: Integer;
begin
  Result := '"';
  for Index := 1 to Length(Text) do
    case Text[Index] of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
      #9: Result := Result + '\t';
      #0..#8, #11, #12, #14..#31:
        Result := Result + '\u' + IntToHex(Ord(Text[Index]), 4);
      '<':
        { Never "</script>" in a script. }
        Result := Result + '<';
    else
      Result := Result + Text[Index];
    end;
  Result := Result + '"';
end;

procedure AddFunction(Catalog: TResourceCatalog; Index: Integer; var Included: array of Boolean;
  var Code: string; Depth: Integer);
var
  Dependencies: TCosmeticStringList;
  Dependency, Item: Integer;
begin
  if (Index < 0) or Included[Index] or (Depth > 16) then
    Exit;
  Included[Index] := True;
  Dependencies := Catalog.Dependencies(Index);
  for Item := 0 to High(Dependencies) do
  begin
    Dependency := Catalog.Find(Dependencies[Item]);
    AddFunction(Catalog, Dependency, Included, Code, Depth + 1);
  end;
  Code := Code + Catalog.Body(Index) + LineEnding;
end;

function ScriptletWorldOf(Catalog: TResourceCatalog; Scriptlet: Integer): TScriptletWorld;
begin
  if (Catalog.Flags(Scriptlet) and ResourceIsolatedWorld) <> 0 then
    Result := ScriptletWorldIsolated
  else
    Result := ScriptletWorldMain;
end;

function AssembleScriptlets(Catalog: TResourceCatalog; const Calls: TScriptletCalls;
  World: TScriptletWorld): string;
var
  Included: array of Boolean;
  Functions, Invocations: string;
  CallIndex, Scriptlet, ArgumentIndex: Integer;
  Arguments: TCosmeticStringList;
begin
  Result := '';
  if (Catalog = nil) or (Length(Calls) = 0) then
    Exit;
  SetLength(Included, Catalog.Count);
  Functions := '';
  Invocations := '';
  for CallIndex := 0 to High(Calls) do
  begin
    Arguments := ParseScriptletArguments(Calls[CallIndex].Body);
    if Length(Arguments) = 0 then
      Continue;
    Scriptlet := Catalog.FindScriptlet(Arguments[0]);
    if Scriptlet < 0 then
      Continue;
    if ((Catalog.Flags(Scriptlet) and ResourceRequiresTrust) <> 0) and not Calls[CallIndex].Trusted then
      Continue;
    if ScriptletWorldOf(Catalog, Scriptlet) <> World then
      Continue;
    AddFunction(Catalog, Scriptlet, Included, Functions, 0);
    Invocations := Invocations + 'try { ' + Catalog.FunctionName(Scriptlet) + '(';
    for ArgumentIndex := 1 to High(Arguments) do
    begin
      if ArgumentIndex > 1 then
        Invocations := Invocations + ', ';
      Invocations := Invocations + JsStringLiteral(Arguments[ArgumentIndex]);
    end;
    Invocations := Invocations + '); } catch (e) { }' + LineEnding;
  end;
  if Invocations = '' then
    Exit;
  Result := '(function uBO_scriptlets() {' + LineEnding + 'const scriptletGlobals = {};' + LineEnding +
    Functions + Invocations + '})();' + LineEnding;
end;

end.
