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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  A list's lines one at a time, trimmed, with uBO's pre-parsing
  directives applied: "!#if EXPRESSION" ... "!#else" ... "!#endif" keep
  or drop the lines between them. An expression is made of the tokens
  below, "!", "&&", "||" and parentheses; tokens it does not know are
  false. "!#include" lines are resolved when a list is downloaded (the
  included file is put in its place), so here they are skipped.

  What this browser is: ext_ublock (uBO's syntax), cap_html_filtering
  (HTML filters work), cap_user_stylesheet (cosmetic filters are a
  user style sheet); none of the env_* browsers.
}
unit ContentBlocking.Preprocessor;

{$mode objfpc}
{$H+}
{$modeswitch advancedrecords}

interface

type
  TListLineReader = record
  private
    FText: string;
    FPosition: Integer;
    { One entry per open "!#if": the lines are kept while every entry is. }
    FKeep: array of Boolean;
    FDepth: Integer;
    FKeepAll: Boolean;
    function Keeping: Boolean;
    function ReadRawLine(out Line: string): Boolean;
  public
    LineNumber: Integer;
    { KeepAll keeps the lines of every "!#if" branch (uBO's npm build
      reads lists that way; its test data expects it). }
    procedure Start(const Text: string; KeepAll: Boolean = False);
    { The next line to compile (trimmed, not empty); False at the end. }
    function Next(out Line: string): Boolean;
  end;

function EvaluateDirectiveExpression(const Expression: string): Boolean;

implementation

uses
  SysUtils;

function TokenValue(const Token: string): Boolean;
begin
  case Token of
    'ext_ublock', 'cap_html_filtering', 'cap_user_stylesheet': Result := True;
  else
    Result := False;
  end;
end;

type
  TExpressionParser = record
    Text: string;
    Position: Integer;
    procedure SkipSpaces;
    function ParseOr: Boolean;
    function ParseAnd: Boolean;
    function ParseUnary: Boolean;
  end;

procedure TExpressionParser.SkipSpaces;
begin
  while (Position <= Length(Text)) and (Text[Position] in [' ', #9]) do
    Inc(Position);
end;

function TExpressionParser.ParseUnary: Boolean;
var
  Start: Integer;
begin
  SkipSpaces;
  if Position > Length(Text) then
    Exit(False);
  if Text[Position] = '!' then
  begin
    Inc(Position);
    Exit(not ParseUnary);
  end;
  if Text[Position] = '(' then
  begin
    Inc(Position);
    Result := ParseOr;
    SkipSpaces;
    if (Position <= Length(Text)) and (Text[Position] = ')') then
      Inc(Position);
    Exit;
  end;
  Start := Position;
  while (Position <= Length(Text)) and (Text[Position] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do
    Inc(Position);
  if Position = Start then
  begin
    Inc(Position);
    Exit(False);
  end;
  Result := TokenValue(Copy(Text, Start, Position - Start));
end;

function TExpressionParser.ParseAnd: Boolean;
var
  Right: Boolean;
begin
  Result := ParseUnary;
  while True do
  begin
    SkipSpaces;
    if (Position < Length(Text)) and (Text[Position] = '&') and (Text[Position + 1] = '&') then
    begin
      Inc(Position, 2);
      Right := ParseUnary;
      Result := Result and Right;
    end
    else
      Break;
  end;
end;

function TExpressionParser.ParseOr: Boolean;
var
  Right: Boolean;
begin
  Result := ParseAnd;
  while True do
  begin
    SkipSpaces;
    if (Position < Length(Text)) and (Text[Position] = '|') and (Text[Position + 1] = '|') then
    begin
      Inc(Position, 2);
      Right := ParseAnd;
      Result := Result or Right;
    end
    else
      Break;
  end;
end;

function EvaluateDirectiveExpression(const Expression: string): Boolean;
var
  Parser: TExpressionParser;
begin
  Parser.Text := Expression;
  Parser.Position := 1;
  Result := Parser.ParseOr;
end;

procedure TListLineReader.Start(const Text: string; KeepAll: Boolean);
begin
  FKeepAll := KeepAll;
  FText := Text;
  FPosition := 1;
  FKeep := nil;
  FDepth := 0;
  LineNumber := 0;
end;

function TListLineReader.Keeping: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to FDepth - 1 do
    if not FKeep[Index] then
      Exit(False);
  Result := True;
end;

{ The next line, untrimmed; False at the end. }
function TListLineReader.ReadRawLine(out Line: string): Boolean;
var
  LineStart, Count: Integer;
begin
  Count := Length(FText);
  if FPosition > Count then
    Exit(False);
  LineStart := FPosition;
  while (FPosition <= Count) and not (FText[FPosition] in [#10, #13]) do
    Inc(FPosition);
  Line := Copy(FText, LineStart, FPosition - LineStart);
  if (FPosition <= Count) and (FText[FPosition] = #13) then
    Inc(FPosition);
  if (FPosition <= Count) and (FText[FPosition] = #10) then
    Inc(FPosition);
  Inc(LineNumber);
  Result := True;
end;

function TListLineReader.Next(out Line: string): Boolean;
var
  Continued: string;
begin
  while ReadRawLine(Line) do
  begin
    Line := Trim(Line);
    if Line = '' then
      Continue;
    { A long filter goes on over the next lines: " \" at the end of a
      line, the next one indented by four spaces. }
    while (Length(Line) >= 2) and (Copy(Line, Length(Line) - 1, 2) = ' \') and
       (Copy(FText, FPosition, 4) = '    ') and ReadRawLine(Continued) do
      Line := TrimRight(Copy(Line, 1, Length(Line) - 2)) + Trim(Continued);
    if Copy(Line, 1, 2) = '!#' then
    begin
      if Copy(Line, 1, 5) = '!#if ' then
      begin
        if FDepth = Length(FKeep) then
          SetLength(FKeep, FDepth + 8);
        FKeep[FDepth] := FKeepAll or EvaluateDirectiveExpression(Copy(Line, 6, MaxInt));
        Inc(FDepth);
        Continue;
      end;
      if Line = '!#else' then
      begin
        if (FDepth > 0) and not FKeepAll then
          FKeep[FDepth - 1] := not FKeep[FDepth - 1];
        Continue;
      end;
      if Line = '!#endif' then
      begin
        if FDepth > 0 then
          Dec(FDepth);
        Continue;
      end;
    end;
    if Keeping then
      Exit(True);
  end;
  Result := False;
end;

end.
