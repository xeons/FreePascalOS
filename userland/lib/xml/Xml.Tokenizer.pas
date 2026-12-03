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
  The XML tokenizer: the lexical layer under every interface of the
  library. It reads the top frame of a TXmlInputStack and hands out one
  token at a time: a run of character data, a character reference
  (decoded and checked), an entity reference (by name: expanding it is
  the parser's business), a start tag with its raw attributes (values
  as written between the quotes, references not yet expanded), an end
  tag, a CDATA section, a comment, a processing instruction, the XML
  declaration, or a whole document type declaration with its internal
  subset as text.

  It knows nothing of trees, namespaces or DTDs, so other parsers can
  be built on it (the browser's Web.Xml.Parser and libsvg's Svg.Xml
  could be): it checks only what is lexical (names, the syntax of each
  markup, "--" in comments, "]]>" in text, "<" in attribute values,
  the characters references stand for) and raises EXmlError at the
  place that is wrong.

  Push parsing: when a frame that is still growing ends inside a token,
  Next answers tkNeedMoreInput and leaves the position where the token
  started, to be read again once more text came (searches for the end
  of a long comment, PI or CDATA section resume where they stopped).
  Text is handed out up to the end of what is there, holding back only
  a "]" or "]]" that could begin "]]>".
}
unit Xml.Tokenizer;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.Limits,
  Xml.Declarations,
  Xml.Input;

type
  TXmlTokenKind = (tkNone, tkNeedMoreInput, tkEndOfFrame, tkText, tkCharacterReference, tkEntityReference,
    tkStartTag, tkEndTag, tkCData, tkComment, tkProcessingInstruction, tkXmlDeclaration, tkDocumentType);

  TXmlRawAttribute = record
    Name: string;
    { As written between the quotes. }
    Value: string;
    Line, Column: Integer;
  end;

  TXmlToken = record
    Kind: TXmlTokenKind;
    { A tag's name, a PI's target, an entity reference's name, the
      document type's name. }
    Name: string;
    { Character data, a CDATA section's, comment's or PI's text. }
    Text: string;
    CodePoint: LongWord;
    Attributes: array of TXmlRawAttribute;
    AttributeCount: Integer;
    SelfClosing: Boolean;
    Declaration: TXmlDeclaration;
    { The document type declaration's parts. }
    PublicId, SystemId: string;
    HasExternalId, HasInternalSubset: Boolean;
    InternalSubset: string;
    SubsetLine, SubsetColumn: Integer;
    { Where the token starts. }
    Line, Column: Integer;
  end;

  TXmlTokenizer = class
  private
    FStack: TXmlInputStack;
    FLimits: TXmlLimits;
    FAllowXmlDeclaration: Boolean;
    { Where a search for the end of a markup stopped when more input was
      needed: the token's start (counted from the stream's start) and
      how far past it the search got. }
    FHintStart: Int64;
    FHintScanned: Integer;
    FFrame: TXmlInputFrame;
    FText: string;
    FLength: Integer;
    FStart: Integer;
    procedure FailAt(Position: Integer; const Reason: string);
    procedure FailLimit(Position: Integer; const Reason: string);
    function EndedIncomplete(Position: Integer; const What: string): TXmlTokenKind;
    function ScanName(var Position: Integer; out Name: string; out Incomplete: Boolean): Boolean;
    function SearchFrom(const Marker: string; MinimumOffset: Integer): Integer;
    procedure RememberSearch(Position: Integer);
    function ScanText(var Token: TXmlToken): TXmlTokenKind;
    function ScanReference(var Token: TXmlToken): TXmlTokenKind;
    function ScanMarkup(var Token: TXmlToken): TXmlTokenKind;
    function ScanStartTag(var Token: TXmlToken): TXmlTokenKind;
    function ScanEndTag(var Token: TXmlToken): TXmlTokenKind;
    function ScanComment(var Token: TXmlToken): TXmlTokenKind;
    function ScanCData(var Token: TXmlToken): TXmlTokenKind;
    function ScanProcessingInstruction(var Token: TXmlToken): TXmlTokenKind;
    function ScanDocumentType(var Token: TXmlToken): TXmlTokenKind;
    procedure Accept(Position: Integer);
  public
    constructor Create(Stack: TXmlInputStack; const Limits: TXmlLimits);
    { The next token of the top frame. }
    function Next(var Token: TXmlToken): TXmlTokenKind;
    { Whether "<?xml ...?>" is the XML declaration (the parser allows
      it at the very start of the document only). }
    property AllowXmlDeclaration: Boolean read FAllowXmlDeclaration write FAllowXmlDeclaration;
  end;

{ A character reference's code point from its digits (after "&#"),
  -1 when they are not a reference to an XML character. }
function DecodeCharacterReference(const Digits: string): LongInt;
{ The PubidChar production. }
function IsPublicIdCharacter(Character: Char): Boolean;
{ Line and Column moved over Text[From .. Before - 1]. }
procedure AdvancePosition(const Text: string; From, Before: Integer; var Line, Column: Integer);

implementation

const
  UnknownMarkup = 'unknown markup: "<!" begins only comments, CDATA sections and the document type ' +
    '(declarations belong in the DTD)';

function IsPublicIdCharacter(Character: Char): Boolean;
begin
  Result := Character in [' ', #13, #10, 'a'..'z', 'A'..'Z', '0'..'9', '-', '''', '(', ')', '+', ',', '.', '/',
    ':', '=', '?', ';', '!', '*', '#', '@', '$', '_', '%'];
end;

procedure AdvancePosition(const Text: string; From, Before: Integer; var Line, Column: Integer);
var
  Index: Integer;
begin
  for Index := From to Before - 1 do
    if Text[Index] = #10 then
    begin
      Inc(Line);
      Column := 1;
    end
    else if (Ord(Text[Index]) and $C0) <> $80 then
      Inc(Column);
end;

function DecodeCharacterReference(const Digits: string): LongInt;
var
  Index, Start: Integer;
  Hexadecimal: Boolean;
  Value: LongInt;
  Digit: Integer;
begin
  Result := -1;
  Hexadecimal := (Digits <> '') and (Digits[1] = 'x');
  if Hexadecimal then
    Start := 2
  else
    Start := 1;
  if Start > Length(Digits) then
    Exit;
  Value := 0;
  for Index := Start to Length(Digits) do
  begin
    case Digits[Index] of
      '0'..'9': Digit := Ord(Digits[Index]) - Ord('0');
      'a'..'f': if Hexadecimal then Digit := Ord(Digits[Index]) - Ord('a') + 10 else Exit;
      'A'..'F': if Hexadecimal then Digit := Ord(Digits[Index]) - Ord('A') + 10 else Exit;
    else
      Exit;
    end;
    if Hexadecimal then
      Value := Value * 16 + Digit
    else
      Value := Value * 10 + Digit;
    if Value > $10FFFF then
      Exit;
  end;
  if IsXmlCharacter(LongWord(Value)) then
    Result := Value;
end;

constructor TXmlTokenizer.Create(Stack: TXmlInputStack; const Limits: TXmlLimits);
begin
  inherited Create;
  FStack := Stack;
  FLimits := Limits;
  FHintStart := -1;
end;

procedure TXmlTokenizer.FailAt(Position: Integer; const Reason: string);
begin
  if Position > FFrame.Position then
    FFrame.MoveTo(Position);
  FStack.Fail(xeNotWellFormed, Reason);
end;

procedure TXmlTokenizer.FailLimit(Position: Integer; const Reason: string);
begin
  if Position > FFrame.Position then
    FFrame.MoveTo(Position);
  FStack.Fail(xeLimit, Reason);
end;

{ The frame ended inside a token: more may come, or it is an error. }
function TXmlTokenizer.EndedIncomplete(Position: Integer; const What: string): TXmlTokenKind;
begin
  if not FFrame.Complete then
    Exit(tkNeedMoreInput);
  if FFrame.Kind = fkGeneralEntity then
    FailAt(Position, What + ' does not end inside the entity "' + FFrame.EntityName + '"')
  else
    FailAt(Position, 'the document ends inside ' + What);
  Result := tkNone;
end;

procedure TXmlTokenizer.Accept(Position: Integer);
begin
  FFrame.MoveTo(Position);
end;

{ A name at Position. False with Incomplete when the text ends before
  it is known to end; False otherwise when no name starts there. }
function TXmlTokenizer.ScanName(var Position: Integer; out Name: string; out Incomplete: Boolean): Boolean;
var
  Index, Count: Integer;
  CodePoint: LongWord;
  First: Boolean;
begin
  Name := '';
  Incomplete := False;
  Index := Position;
  First := True;
  while True do
  begin
    if Index > FLength then
    begin
      if not FFrame.Complete then
      begin
        Incomplete := True;
        Exit(False);
      end;
      Break;
    end;
    if Ord(FText[Index]) < $80 then
    begin
      CodePoint := Ord(FText[Index]);
      Count := 1;
    end
    else
    begin
      Count := Utf8SequenceLength(FText[Index]);
      if Index + Count - 1 > FLength then
      begin
        if not FFrame.Complete then
        begin
          Incomplete := True;
          Exit(False);
        end;
        Break;
      end;
      CodePoint := DecodeUtf8(FText, Index);
      Dec(Index, Count);
    end;
    if First then
    begin
      if not IsNameStartCodePoint(CodePoint) then
        Exit(False);
    end
    else if not IsNameCodePoint(CodePoint) then
      Break;
    First := False;
    Inc(Index, Count);
    if Index - Position > FLimits.MaximumNameLength then
      FailLimit(Position, 'a name is longer than ' + IntToStr(FLimits.MaximumNameLength) + ' bytes');
  end;
  if First then
    Exit(False);
  Name := Copy(FText, Position, Index - Position);
  Position := Index;
  Result := True;
end;

{ Marker's position at or after the token start + MinimumOffset,
  resuming a search that stopped for more input; 0 when not there. }
function TXmlTokenizer.SearchFrom(const Marker: string; MinimumOffset: Integer): Integer;
var
  From: Integer;
begin
  From := FStart + MinimumOffset;
  if (FHintStart = FFrame.Dropped + FStart) and (FHintScanned > MinimumOffset) then
    From := FStart + FHintScanned;
  Result := Pos(Marker, FText, From);
end;

procedure TXmlTokenizer.RememberSearch(Position: Integer);
begin
  FHintStart := FFrame.Dropped + FStart;
  { The marker may be split by the end of the text. }
  FHintScanned := Position - FStart - 3;
  if FHintScanned < 0 then
    FHintScanned := 0;
end;

function TXmlTokenizer.Next(var Token: TXmlToken): TXmlTokenKind;
begin
  FFrame := FStack.Top;
  FText := FFrame.Text;
  FLength := Length(FText);
  FStart := FFrame.Position;
  Token.Kind := tkNone;
  if FStart > FLength then
  begin
    if FFrame.Complete then
      Result := tkEndOfFrame
    else
      Result := tkNeedMoreInput;
    Token.Kind := Result;
    Exit;
  end;
  Token.Line := FFrame.Line;
  Token.Column := FFrame.Column;
  case FText[FStart] of
    '<': Result := ScanMarkup(Token);
    '&': Result := ScanReference(Token);
  else
    Result := ScanText(Token);
  end;
  Token.Kind := Result;
end;

function TXmlTokenizer.ScanText(var Token: TXmlToken): TXmlTokenKind;
var
  Index, Finish: Integer;
begin
  Index := FStart;
  while (Index <= FLength) and (FText[Index] <> '<') and (FText[Index] <> '&') do
  begin
    if (FText[Index] = ']') and (Index + 2 <= FLength) and (FText[Index + 1] = ']') and (FText[Index + 2] = '>') then
      FailAt(Index, '"]]>" is not allowed in text');
    Inc(Index);
  end;
  Finish := Index;
  if (Index > FLength) and not FFrame.Complete then
  begin
    { "]" or "]]" at the end could begin "]]>". }
    if (Finish - 1 >= FStart) and (FText[Finish - 1] = ']') then
    begin
      Dec(Finish);
      if (Finish - 1 >= FStart) and (FText[Finish - 1] = ']') then
        Dec(Finish);
    end;
    if Finish = FStart then
      Exit(tkNeedMoreInput);
  end;
  Token.Text := Copy(FText, FStart, Finish - FStart);
  Accept(Finish);
  Result := tkText;
end;

function TXmlTokenizer.ScanReference(var Token: TXmlToken): TXmlTokenKind;
var
  Index, Value: Integer;
  Name: string;
  Incomplete: Boolean;
begin
  Index := FStart + 1;
  if Index > FLength then
    Exit(EndedIncomplete(Index, 'a reference'));
  if FText[Index] = '#' then
  begin
    Inc(Index);
    while (Index <= FLength) and (FText[Index] <> ';') and (Index - FStart < FLimits.MaximumNameLength) and
      (FText[Index] in ['0'..'9', 'a'..'f', 'A'..'F', 'x']) do
      Inc(Index);
    if Index > FLength then
      Exit(EndedIncomplete(Index, 'a character reference'));
    if FText[Index] <> ';' then
      FailAt(Index, 'a character reference must end with ";"');
    Value := DecodeCharacterReference(Copy(FText, FStart + 2, Index - FStart - 2));
    if Value < 0 then
      FailAt(FStart, '"' + Copy(FText, FStart, Index - FStart + 1) + '" is not a reference to an XML character');
    Token.CodePoint := LongWord(Value);
    Accept(Index + 1);
    Exit(tkCharacterReference);
  end;
  if not ScanName(Index, Name, Incomplete) then
  begin
    if Incomplete then
      Exit(tkNeedMoreInput);
    FailAt(Index, '"&" must begin a reference (write "&amp;" for the character)');
  end;
  if Index > FLength then
    Exit(EndedIncomplete(Index, 'an entity reference'));
  if FText[Index] <> ';' then
    FailAt(Index, 'the reference to "' + Name + '" must end with ";"');
  Token.Name := Name;
  Accept(Index + 1);
  Result := tkEntityReference;
end;

function TXmlTokenizer.ScanMarkup(var Token: TXmlToken): TXmlTokenKind;
var
  Following: Char;
begin
  if FStart + 1 > FLength then
    Exit(EndedIncomplete(FStart + 1, 'markup'));
  Following := FText[FStart + 1];
  case Following of
    '/': Result := ScanEndTag(Token);
    '?': Result := ScanProcessingInstruction(Token);
    '!':
      begin
        if FStart + 2 > FLength then
          Exit(EndedIncomplete(FStart + 2, 'markup'));
        if FText[FStart + 2] = '-' then
        begin
          if FStart + 3 > FLength then
            Exit(EndedIncomplete(FStart + 3, 'markup'));
          if FText[FStart + 3] <> '-' then
            FailAt(FStart, '"<!-" does not begin a comment');
          Result := ScanComment(Token);
        end
        else if FText[FStart + 2] = '[' then
        begin
          if FStart + 8 > FLength then
          begin
            if Copy(FText, FStart, 9) <> Copy('<![CDATA[', 1, FLength - FStart + 1) then
              FailAt(FStart, '"<![" does not begin a CDATA section');
            Exit(EndedIncomplete(FLength + 1, 'markup'));
          end;
          if Copy(FText, FStart, 9) <> '<![CDATA[' then
            FailAt(FStart, '"<![" does not begin a CDATA section');
          Result := ScanCData(Token);
        end
        else
        begin
          if FStart + 8 > FLength then
          begin
            if Copy(FText, FStart, 9) <> Copy('<!DOCTYPE', 1, FLength - FStart + 1) then
              FailAt(FStart, UnknownMarkup);
            Exit(EndedIncomplete(FLength + 1, 'markup'));
          end;
          if Copy(FText, FStart, 9) <> '<!DOCTYPE' then
            FailAt(FStart, UnknownMarkup);
          Result := ScanDocumentType(Token);
        end;
      end;
  else
    Result := ScanStartTag(Token);
  end;
end;

function TXmlTokenizer.ScanStartTag(var Token: TXmlToken): TXmlTokenKind;
var
  Index, ValueStart, NameStart, AttributeLine, AttributeColumn, CountedTo: Integer;
  Name, AttributeName: string;
  Incomplete, HadSpace: Boolean;
  Quote: Char;
begin
  Index := FStart + 1;
  if not ScanName(Index, Name, Incomplete) then
  begin
    if Incomplete then
      Exit(tkNeedMoreInput);
    FailAt(Index, '"<" must begin a tag (write "&lt;" for the character)');
  end;
  Token.Name := Name;
  Token.AttributeCount := 0;
  Token.SelfClosing := False;
  AttributeLine := Token.Line;
  AttributeColumn := Token.Column;
  CountedTo := FStart;
  while True do
  begin
    HadSpace := False;
    while (Index <= FLength) and IsXmlWhitespace(FText[Index]) do
    begin
      Inc(Index);
      HadSpace := True;
    end;
    if Index > FLength then
      Exit(EndedIncomplete(Index, 'the start tag of "' + Name + '"'));
    if FText[Index] = '>' then
    begin
      Inc(Index);
      Break;
    end;
    if FText[Index] = '/' then
    begin
      if Index + 1 > FLength then
        Exit(EndedIncomplete(Index + 1, 'the start tag of "' + Name + '"'));
      if FText[Index + 1] <> '>' then
        FailAt(Index, '"/" must be followed by ">" in a tag');
      Token.SelfClosing := True;
      Inc(Index, 2);
      Break;
    end;
    if not HadSpace then
      FailAt(Index, 'white space is needed before an attribute');
    NameStart := Index;
    if not ScanName(Index, AttributeName, Incomplete) then
    begin
      if Incomplete then
        Exit(tkNeedMoreInput);
      FailAt(Index, 'an attribute name or the end of the tag expected');
    end;
    while (Index <= FLength) and IsXmlWhitespace(FText[Index]) do
      Inc(Index);
    if Index > FLength then
      Exit(EndedIncomplete(Index, 'the start tag of "' + Name + '"'));
    if FText[Index] <> '=' then
      FailAt(Index, '"=" expected after the attribute "' + AttributeName + '"');
    Inc(Index);
    while (Index <= FLength) and IsXmlWhitespace(FText[Index]) do
      Inc(Index);
    if Index > FLength then
      Exit(EndedIncomplete(Index, 'the start tag of "' + Name + '"'));
    if not (FText[Index] in ['"', '''']) then
      FailAt(Index, 'the value of the attribute "' + AttributeName + '" must be in quotes');
    Quote := FText[Index];
    Inc(Index);
    ValueStart := Index;
    while (Index <= FLength) and (FText[Index] <> Quote) do
    begin
      if FText[Index] = '<' then
        FailAt(Index, '"<" is not allowed in an attribute value');
      Inc(Index);
    end;
    if Index > FLength then
      Exit(EndedIncomplete(Index, 'the value of the attribute "' + AttributeName + '"'));
    if Index - ValueStart > FLimits.MaximumTextLength then
      FailLimit(ValueStart, 'an attribute value is longer than ' + IntToStr(FLimits.MaximumTextLength) + ' bytes');
    if Token.AttributeCount >= FLimits.MaximumAttributeCount then
      FailLimit(ValueStart, 'an element has more than ' + IntToStr(FLimits.MaximumAttributeCount) + ' attributes');
    if Token.AttributeCount >= Length(Token.Attributes) then
      SetLength(Token.Attributes, Token.AttributeCount * 2 + 4);
    AdvancePosition(FText, CountedTo, NameStart, AttributeLine, AttributeColumn);
    CountedTo := NameStart;
    Token.Attributes[Token.AttributeCount].Name := AttributeName;
    Token.Attributes[Token.AttributeCount].Value := Copy(FText, ValueStart, Index - ValueStart);
    Token.Attributes[Token.AttributeCount].Line := AttributeLine;
    Token.Attributes[Token.AttributeCount].Column := AttributeColumn;
    Inc(Token.AttributeCount);
    Inc(Index);
  end;
  Accept(Index);
  Result := tkStartTag;
end;

function TXmlTokenizer.ScanEndTag(var Token: TXmlToken): TXmlTokenKind;
var
  Index: Integer;
  Name: string;
  Incomplete: Boolean;
begin
  Index := FStart + 2;
  if not ScanName(Index, Name, Incomplete) then
  begin
    if Incomplete then
      Exit(tkNeedMoreInput);
    FailAt(Index, 'a name expected after "</"');
  end;
  while (Index <= FLength) and IsXmlWhitespace(FText[Index]) do
    Inc(Index);
  if Index > FLength then
    Exit(EndedIncomplete(Index, 'the end tag of "' + Name + '"'));
  if FText[Index] <> '>' then
    FailAt(Index, '">" expected to end the end tag of "' + Name + '"');
  Token.Name := Name;
  Accept(Index + 1);
  Result := tkEndTag;
end;

function TXmlTokenizer.ScanComment(var Token: TXmlToken): TXmlTokenKind;
var
  Found: Integer;
begin
  Found := SearchFrom('--', 4);
  if Found = 0 then
  begin
    if not FFrame.Complete then
    begin
      RememberSearch(FLength + 1);
      Exit(tkNeedMoreInput);
    end;
    Exit(EndedIncomplete(FLength + 1, 'a comment'));
  end;
  if Found + 2 > FLength then
  begin
    RememberSearch(Found);
    Exit(EndedIncomplete(Found + 2, 'a comment'));
  end;
  if FText[Found + 2] <> '>' then
    FailAt(Found, '"--" is not allowed inside a comment');
  if Found - FStart - 4 > FLimits.MaximumTextLength then
    FailLimit(FStart, 'a comment is longer than ' + IntToStr(FLimits.MaximumTextLength) + ' bytes');
  Token.Text := Copy(FText, FStart + 4, Found - FStart - 4);
  Accept(Found + 3);
  Result := tkComment;
end;

function TXmlTokenizer.ScanCData(var Token: TXmlToken): TXmlTokenKind;
var
  Found: Integer;
begin
  Found := SearchFrom(']]>', 9);
  if Found = 0 then
  begin
    RememberSearch(FLength + 1);
    Exit(EndedIncomplete(FLength + 1, 'a CDATA section'));
  end;
  if Found - FStart - 9 > FLimits.MaximumTextLength then
    FailLimit(FStart, 'a CDATA section is longer than ' + IntToStr(FLimits.MaximumTextLength) + ' bytes');
  Token.Text := Copy(FText, FStart + 9, Found - FStart - 9);
  Accept(Found + 3);
  Result := tkCData;
end;

function TXmlTokenizer.ScanProcessingInstruction(var Token: TXmlToken): TXmlTokenKind;
var
  Index, Found, Consumed, ErrorOffset: Integer;
  Target, Error: string;
  Incomplete: Boolean;
begin
  if FAllowXmlDeclaration and (FFrame.Kind = fkDocument) and (FStart + 5 <= FLength) and
    StartsXmlDeclaration(FText, FStart) then
  begin
    case ParseXmlDeclaration(FText, FStart, False, Token.Declaration, Consumed, Error, ErrorOffset) of
      drIncomplete:
        Exit(EndedIncomplete(FLength + 1, 'the XML declaration'));
      drError:
        FailAt(FStart + ErrorOffset, Error);
    end;
    Accept(FStart + Consumed);
    Exit(tkXmlDeclaration);
  end;
  Index := FStart + 2;
  if not ScanName(Index, Target, Incomplete) then
  begin
    if Incomplete then
      Exit(tkNeedMoreInput);
    FailAt(Index, 'a processing instruction needs a target name');
  end;
  if LowerCase(Target) = 'xml' then
  begin
    if (Target = 'xml') and (FFrame.Kind = fkDocument) and (Index <= FLength) and IsXmlWhitespace(FText[Index]) then
      FailAt(FStart, 'the XML declaration is allowed only at the very start of the document')
    else
      FailAt(FStart, 'the processing instruction target "' + Target + '" is reserved');
  end;
  if Index > FLength then
    Exit(EndedIncomplete(Index, 'a processing instruction'));
  if (FText[Index] = '?') then
  begin
    if Index + 1 > FLength then
      Exit(EndedIncomplete(Index + 1, 'a processing instruction'));
    if FText[Index + 1] = '>' then
    begin
      Token.Name := Target;
      Token.Text := '';
      Accept(Index + 2);
      Exit(tkProcessingInstruction);
    end;
  end;
  if not IsXmlWhitespace(FText[Index]) then
    FailAt(Index, 'white space is needed after the processing instruction target "' + Target + '"');
  while (Index <= FLength) and IsXmlWhitespace(FText[Index]) do
    Inc(Index);
  Found := SearchFrom('?>', Index - FStart);
  if Found = 0 then
  begin
    RememberSearch(FLength + 1);
    Exit(EndedIncomplete(FLength + 1, 'a processing instruction'));
  end;
  if Found - Index > FLimits.MaximumTextLength then
    FailLimit(FStart, 'a processing instruction is longer than ' + IntToStr(FLimits.MaximumTextLength) + ' bytes');
  Token.Name := Target;
  if Found < Index then
    Token.Text := ''
  else
    Token.Text := Copy(FText, Index, Found - Index);
  Accept(Found + 2);
  Result := tkProcessingInstruction;
end;

function TXmlTokenizer.ScanDocumentType(var Token: TXmlToken): TXmlTokenKind;
var
  Index, LiteralStart, SubsetStart, SubsetEnd, Found: Integer;
  Name, Keyword: string;
  Incomplete: Boolean;
  Quote: Char;

  function SkipSpace: Boolean;
  begin
    Result := False;
    while (Index <= FLength) and IsXmlWhitespace(FText[Index]) do
    begin
      Inc(Index);
      Result := True;
    end;
  end;

  { A quoted literal at Index into Value; False when the text ended. }
  function ReadLiteral(out Value: string; PublicId: Boolean): Boolean;
  var
    Position: Integer;
  begin
    Value := '';
    if Index > FLength then
      Exit(False);
    if not (FText[Index] in ['"', '''']) then
      FailAt(Index, 'a quoted literal expected in the document type declaration');
    Quote := FText[Index];
    LiteralStart := Index + 1;
    Position := LiteralStart;
    while (Position <= FLength) and (FText[Position] <> Quote) do
    begin
      if PublicId and not IsPublicIdCharacter(FText[Position]) then
        FailAt(Position, 'the character "' + FText[Position] + '" is not allowed in a public identifier');
      Inc(Position);
    end;
    if Position > FLength then
      Exit(False);
    Value := Copy(FText, LiteralStart, Position - LiteralStart);
    Index := Position + 1;
    Result := True;
  end;

begin
  Index := FStart + 9;
  if Index > FLength then
    Exit(EndedIncomplete(Index, 'the document type declaration'));
  if not SkipSpace then
    FailAt(Index, 'white space is needed after "<!DOCTYPE"');
  if not ScanName(Index, Name, Incomplete) then
  begin
    if Incomplete then
      Exit(tkNeedMoreInput);
    FailAt(Index, 'the document type declaration needs a name');
  end;
  Token.Name := Name;
  Token.PublicId := '';
  Token.SystemId := '';
  Token.HasExternalId := False;
  Token.HasInternalSubset := False;
  Token.InternalSubset := '';
  if SkipSpace and (Index <= FLength) and (FText[Index] in ['S', 'P']) then
  begin
    Found := Index;
    while (Index <= FLength) and (FText[Index] in ['A'..'Z']) do
      Inc(Index);
    if Index > FLength then
      Exit(EndedIncomplete(Index, 'the document type declaration'));
    Keyword := Copy(FText, Found, Index - Found);
    if (Keyword <> 'SYSTEM') and (Keyword <> 'PUBLIC') then
      FailAt(Found, '"SYSTEM" or "PUBLIC" expected in the document type declaration');
    if not SkipSpace then
    begin
      if Index > FLength then
        Exit(EndedIncomplete(Index, 'the document type declaration'));
      FailAt(Index, 'white space is needed after "' + Keyword + '"');
    end;
    if Keyword = 'PUBLIC' then
    begin
      if not ReadLiteral(Token.PublicId, True) then
        Exit(EndedIncomplete(FLength + 1, 'the document type declaration'));
      if not SkipSpace then
      begin
        if Index > FLength then
          Exit(EndedIncomplete(Index, 'the document type declaration'));
        FailAt(Index, 'white space is needed before the system identifier');
      end;
    end;
    if not ReadLiteral(Token.SystemId, False) then
      Exit(EndedIncomplete(FLength + 1, 'the document type declaration'));
    Token.HasExternalId := True;
    SkipSpace;
  end;
  if Index > FLength then
    Exit(EndedIncomplete(Index, 'the document type declaration'));
  if FText[Index] = '[' then
  begin
    Inc(Index);
    SubsetStart := Index;
    SubsetEnd := 0;
    { The subset's end: a "]" outside literals, comments and PIs. }
    while Index <= FLength do
    begin
      if Index - FStart > FLimits.MaximumDtdLength then
        FailLimit(FStart, 'the document type declaration is longer than ' + IntToStr(FLimits.MaximumDtdLength) +
          ' bytes');
      case FText[Index] of
        ']':
          begin
            SubsetEnd := Index;
            Break;
          end;
        '"', '''':
          begin
            Quote := FText[Index];
            Inc(Index);
            while (Index <= FLength) and (FText[Index] <> Quote) do
              Inc(Index);
            if Index > FLength then
              Break;
            Inc(Index);
          end;
        '<':
          if (Index + 3 <= FLength) and (Copy(FText, Index, 4) = '<!--') then
          begin
            Found := Pos('-->', FText, Index + 4);
            if Found = 0 then
            begin
              Index := FLength + 1;
              Break;
            end;
            Index := Found + 3;
          end
          else if (Index + 1 <= FLength) and (FText[Index + 1] = '?') then
          begin
            Found := Pos('?>', FText, Index + 2);
            if Found = 0 then
            begin
              Index := FLength + 1;
              Break;
            end;
            Index := Found + 2;
          end
          else if Index + 3 > FLength then
          begin
            Index := FLength + 1;
            Break;
          end
          else
            Inc(Index);
      else
        Inc(Index);
      end;
    end;
    if SubsetEnd = 0 then
      Exit(EndedIncomplete(FLength + 1, 'the document type declaration'));
    Token.HasInternalSubset := True;
    Token.InternalSubset := Copy(FText, SubsetStart, SubsetEnd - SubsetStart);
    Token.SubsetLine := Token.Line;
    Token.SubsetColumn := Token.Column;
    AdvancePosition(FText, FStart, SubsetStart, Token.SubsetLine, Token.SubsetColumn);
    Index := SubsetEnd + 1;
    SkipSpace;
    if Index > FLength then
      Exit(EndedIncomplete(Index, 'the document type declaration'));
  end;
  if FText[Index] <> '>' then
    FailAt(Index, '">" expected to end the document type declaration');
  Accept(Index + 1);
  Result := tkDocumentType;
end;

end.
