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
  Masks: file name masks with the interface of Lazarus' LazUtils unit of
  the same name, so programs written for it compile here.

    *        any run of characters, none included
    ?        exactly one character
    [abc]    one of the characters in the set; [a-z] a range of them
    [!abc]   one character not in the set ([^abc] too)

  A ']' right after '[' (or after '[!') belongs to the set, as does a
  '-' first or last in it; a set without its closing ']' raises
  EMaskError (when the mask is made). Characters are UTF-8 code
  points: '?' takes 'é' as one. Unless asked to be case sensitive,
  masks compare after lower-casing both sides (AnsiLowerCase: the
  Unicode case mapping).

  The Windows variants (MatchesWindowsMask, TMask.MatchesWindowsMask)
  read a mask as the Windows command line does: '*.*' matches every
  name, also one without a dot, and a mask ending in '.' matches names
  without an extension ('*.' those with no dot at all, 'readme.' just
  'readme').

  Matching walks the name once, going back only to the character after
  the last '*' tried, so no mask takes more than name length times mask
  length steps.
}
{$mode objfpc}
{$H+}
unit Masks;

interface

uses
  SysUtils, Classes;

type
  EMaskError = class(Exception);

  TMaskCharacterRange = record
    First, Last: LongWord;
  end;

  TMaskTokenKind = (mtLiteral, mtAnyCharacter, mtAnyText, mtCharacterSet);

  TMaskToken = record
    Kind: TMaskTokenKind;
    { mtLiteral: the character. }
    Character: LongWord;
    { mtCharacterSet: its characters and ranges, and whether it matches the
      characters outside them instead. }
    Ranges: array of TMaskCharacterRange;
    Negated: Boolean;
  end;

  TMaskTokens = array of TMaskToken;

  { One mask, parsed once and matched against any number of names. }
  TMask = class
  private
    FMask: String;
    FCaseSensitive: Boolean;
    FTokens: TMaskTokens;
    FWindowsTokens: TMaskTokens;
    FWindowsParsed: Boolean;
    FWindowsNoExtension: Boolean;
    function Fold(const Text: String): String;
  public
    constructor Create(const AValue: String; ACaseSensitive: Boolean = False);
    function Matches(const AFileName: String): Boolean;
    function MatchesWindowsMask(const AFileName: String): Boolean;
    property Mask: String read FMask;
    property CaseSensitive: Boolean read FCaseSensitive;
  end;

  { Several masks separated by a character (';' by default); a name
    matches the list if it matches one of them. Empty masks are left
    out. }
  TMaskList = class
  private
    FMasks: TFPList;
    function GetCount: Integer;
    function GetItem(Index: Integer): TMask;
  public
    constructor Create(const AValue: String; ASeparator: Char = ';'; ACaseSensitive: Boolean = False);
    destructor Destroy; override;
    function Matches(const AFileName: String): Boolean;
    function MatchesWindowsMask(const AFileName: String): Boolean;
    property Count: Integer read GetCount;
    property Items[Index: Integer]: TMask read GetItem;
  end;

function MatchesMask(const FileName, Mask: String; CaseSensitive: Boolean = False): Boolean;
function MatchesWindowsMask(const FileName, Mask: String; CaseSensitive: Boolean = False): Boolean;
function MatchesMaskList(const FileName, Mask: String; Separator: Char = ';';
  CaseSensitive: Boolean = False): Boolean;
function MatchesWindowsMaskList(const FileName, Mask: String; Separator: Char = ';';
  CaseSensitive: Boolean = False): Boolean;

implementation

type
  TCodePoints = array of LongWord;

resourcestring
  SMaskUnclosedSet = 'Mask "%s": "[" at character %d has no closing "]"';

{ --- Characters ------------------------------------------------------------- }

{ The code points of UTF-8 text; a byte that starts no well formed
  sequence is taken as the code point of its own value, so any text
  can be matched. }
function DecodeCodePoints(const Text: String): TCodePoints;
var
  Index, Count, Extra, Used: Integer;
  Lead: Byte;
  CodePoint: LongWord;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  Count := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    Lead := Byte(Text[Index]);
    case Lead of
      $C2..$DF: begin Extra := 1; CodePoint := Lead and $1F; end;
      $E0..$EF: begin Extra := 2; CodePoint := Lead and $0F; end;
      $F0..$F4: begin Extra := 3; CodePoint := Lead and $07; end;
    else
      Extra := 0;
      CodePoint := Lead;
    end;
    Used := 0;
    while (Used < Extra) and (Index + Used + 1 <= Length(Text)) and
      ((Byte(Text[Index + Used + 1]) and $C0) = $80) do
    begin
      CodePoint := (CodePoint shl 6) or (Byte(Text[Index + Used + 1]) and $3F);
      Inc(Used);
    end;
    if Used < Extra then
    begin
      { Cut short: the lead byte stands for itself. }
      CodePoint := Lead;
      Used := 0;
    end;
    Result[Count] := CodePoint;
    Inc(Count);
    Inc(Index, Used + 1);
  end;
  SetLength(Result, Count);
end;

{ --- Parsing ---------------------------------------------------------------- }

procedure AddRange(var Token: TMaskToken; First, Last: LongWord);
var
  Count: Integer;
begin
  Count := Length(Token.Ranges);
  SetLength(Token.Ranges, Count + 1);
  Token.Ranges[Count].First := First;
  Token.Ranges[Count].Last := Last;
end;

{ Reads the set starting at Characters[Index] ('['), leaving Index on
  its closing ']'. }
function ParseCharacterSet(const Mask: String; const Characters: TCodePoints; var Index: Integer): TMaskToken;
var
  Start: Integer;
  First: LongWord;
begin
  Start := Index;
  Result.Kind := mtCharacterSet;
  Result.Character := 0;
  Result.Ranges := nil;
  Result.Negated := False;
  Inc(Index);
  if (Index <= High(Characters)) and ((Characters[Index] = Ord('!')) or (Characters[Index] = Ord('^'))) then
  begin
    Result.Negated := True;
    Inc(Index);
  end;
  { A ']' first is a member. }
  if (Index <= High(Characters)) and (Characters[Index] = Ord(']')) then
  begin
    AddRange(Result, Ord(']'), Ord(']'));
    Inc(Index);
  end;
  while (Index <= High(Characters)) and (Characters[Index] <> Ord(']')) do
  begin
    First := Characters[Index];
    if (Index + 1 <= High(Characters)) and (Characters[Index + 1] = Ord('-')) and
      (Index + 2 <= High(Characters)) and (Characters[Index + 2] <> Ord(']')) then
    begin
      if Characters[Index + 2] < First then
        AddRange(Result, Characters[Index + 2], First)
      else
        AddRange(Result, First, Characters[Index + 2]);
      Inc(Index, 3);
    end
    else
    begin
      AddRange(Result, First, First);
      Inc(Index);
    end;
  end;
  if Index > High(Characters) then
    raise EMaskError.CreateFmt(SMaskUnclosedSet, [Mask, Start + 1]);
end;

function ParseMask(const Mask, FoldedMask: String): TMaskTokens;
var
  Characters: TCodePoints;
  Index, Count: Integer;
begin
  Result := nil;
  Characters := DecodeCodePoints(FoldedMask);
  SetLength(Result, Length(Characters));
  Count := 0;
  Index := 0;
  while Index <= High(Characters) do
  begin
    case Characters[Index] of
      Ord('*'):
        begin
          { A run of stars is one. }
          if (Count = 0) or (Result[Count - 1].Kind <> mtAnyText) then
          begin
            Result[Count].Kind := mtAnyText;
            Inc(Count);
          end;
        end;
      Ord('?'):
        begin
          Result[Count].Kind := mtAnyCharacter;
          Inc(Count);
        end;
      Ord('['):
        begin
          Result[Count] := ParseCharacterSet(Mask, Characters, Index);
          Inc(Count);
        end;
    else
      Result[Count].Kind := mtLiteral;
      Result[Count].Character := Characters[Index];
      Inc(Count);
    end;
    Inc(Index);
  end;
  SetLength(Result, Count);
end;

{ --- Matching ---------------------------------------------------------------- }

function InCharacterSet(const Token: TMaskToken; Character: LongWord): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to High(Token.Ranges) do
    if (Character >= Token.Ranges[Index].First) and (Character <= Token.Ranges[Index].Last) then
    begin
      Result := True;
      Break;
    end;
  Result := Result <> Token.Negated;
end;

function TokenMatches(const Token: TMaskToken; Character: LongWord): Boolean;
begin
  case Token.Kind of
    mtLiteral: Result := Token.Character = Character;
    mtAnyCharacter: Result := True;
    mtCharacterSet: Result := InCharacterSet(Token, Character);
  else
    Result := False;
  end;
end;

{ The usual wildcard walk: on a mismatch, the last '*' takes one more
  character and the walk goes on after it. }
function TokensMatch(const Tokens: TMaskTokens; const Characters: TCodePoints): Boolean;
var
  TokenIndex, CharacterIndex: Integer;
  StarToken, StarCharacter: Integer;
begin
  TokenIndex := 0;
  CharacterIndex := 0;
  StarToken := -1;
  StarCharacter := 0;
  while CharacterIndex <= High(Characters) do
  begin
    if (TokenIndex <= High(Tokens)) and (Tokens[TokenIndex].Kind = mtAnyText) then
    begin
      StarToken := TokenIndex;
      StarCharacter := CharacterIndex;
      Inc(TokenIndex);
    end
    else if (TokenIndex <= High(Tokens)) and TokenMatches(Tokens[TokenIndex], Characters[CharacterIndex]) then
    begin
      Inc(TokenIndex);
      Inc(CharacterIndex);
    end
    else if StarToken >= 0 then
    begin
      Inc(StarCharacter);
      CharacterIndex := StarCharacter;
      TokenIndex := StarToken + 1;
    end
    else
      Exit(False);
  end;
  while (TokenIndex <= High(Tokens)) and (Tokens[TokenIndex].Kind = mtAnyText) do
    Inc(TokenIndex);
  Result := TokenIndex > High(Tokens);
end;

{ --- TMask -------------------------------------------------------------------- }

constructor TMask.Create(const AValue: String; ACaseSensitive: Boolean);
begin
  inherited Create;
  FMask := AValue;
  FCaseSensitive := ACaseSensitive;
  FTokens := ParseMask(FMask, Fold(FMask));
end;

function TMask.Fold(const Text: String): String;
begin
  if FCaseSensitive then
    Result := Text
  else
    Result := AnsiLowerCase(Text);
end;

function TMask.Matches(const AFileName: String): Boolean;
begin
  Result := TokensMatch(FTokens, DecodeCodePoints(Fold(AFileName)));
end;

function TMask.MatchesWindowsMask(const AFileName: String): Boolean;
var
  WindowsMask: String;
begin
  if not FWindowsParsed then
  begin
    WindowsMask := FMask;
    if WindowsMask = '*.*' then
      WindowsMask := '*'
    else if (Length(WindowsMask) > 1) and (WindowsMask[Length(WindowsMask)] = '.') then
    begin
      FWindowsNoExtension := True;
      SetLength(WindowsMask, Length(WindowsMask) - 1);
    end;
    FWindowsTokens := ParseMask(FMask, Fold(WindowsMask));
    FWindowsParsed := True;
  end;
  if FWindowsNoExtension and (Pos('.', AFileName) > 0) then
    Exit(False);
  Result := TokensMatch(FWindowsTokens, DecodeCodePoints(Fold(AFileName)));
end;

{ --- TMaskList ---------------------------------------------------------------- }

constructor TMaskList.Create(const AValue: String; ASeparator: Char; ACaseSensitive: Boolean);
var
  Start, Finish: Integer;
begin
  inherited Create;
  FMasks := TFPList.Create;
  Start := 1;
  while Start <= Length(AValue) do
  begin
    Finish := Start;
    while (Finish <= Length(AValue)) and (AValue[Finish] <> ASeparator) do
      Inc(Finish);
    if Finish > Start then
      FMasks.Add(TMask.Create(Copy(AValue, Start, Finish - Start), ACaseSensitive));
    Start := Finish + 1;
  end;
end;

destructor TMaskList.Destroy;
var
  Index: Integer;
begin
  if FMasks <> nil then
    for Index := 0 to FMasks.Count - 1 do
      TMask(FMasks[Index]).Free;
  FMasks.Free;
  inherited Destroy;
end;

function TMaskList.GetCount: Integer;
begin
  Result := FMasks.Count;
end;

function TMaskList.GetItem(Index: Integer): TMask;
begin
  Result := TMask(FMasks[Index]);
end;

function TMaskList.Matches(const AFileName: String): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to FMasks.Count - 1 do
    if TMask(FMasks[Index]).Matches(AFileName) then
      Exit(True);
end;

function TMaskList.MatchesWindowsMask(const AFileName: String): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to FMasks.Count - 1 do
    if TMask(FMasks[Index]).MatchesWindowsMask(AFileName) then
      Exit(True);
end;

{ --- Routines ------------------------------------------------------------------ }

function MatchesMask(const FileName, Mask: String; CaseSensitive: Boolean): Boolean;
var
  Parsed: TMask;
begin
  Parsed := TMask.Create(Mask, CaseSensitive);
  try
    Result := Parsed.Matches(FileName);
  finally
    Parsed.Free;
  end;
end;

function MatchesWindowsMask(const FileName, Mask: String; CaseSensitive: Boolean): Boolean;
var
  Parsed: TMask;
begin
  Parsed := TMask.Create(Mask, CaseSensitive);
  try
    Result := Parsed.MatchesWindowsMask(FileName);
  finally
    Parsed.Free;
  end;
end;

function MatchesMaskList(const FileName, Mask: String; Separator: Char; CaseSensitive: Boolean): Boolean;
var
  List: TMaskList;
begin
  List := TMaskList.Create(Mask, Separator, CaseSensitive);
  try
    Result := List.Matches(FileName);
  finally
    List.Free;
  end;
end;

function MatchesWindowsMaskList(const FileName, Mask: String; Separator: Char; CaseSensitive: Boolean): Boolean;
var
  List: TMaskList;
begin
  List := TMaskList.Create(Mask, Separator, CaseSensitive);
  try
    Result := List.MatchesWindowsMask(FileName);
  finally
    List.Free;
  end;
end;

end.
