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
  The XML declaration at the start of a document and the text
  declaration at the start of an external parsed entity:

    XMLDecl  ::= '<?xml' VersionInfo EncodingDecl? SDDecl? S? '?>'
    TextDecl ::= '<?xml' VersionInfo? EncodingDecl S? '?>'

  read strictly (the pseudo-attributes in that order, white space
  before each, the version 1.x, an encoding name, standalone yes or
  no). The encoding itself was already chosen by the decoder from the
  bytes; the parser checks here that the declaration is right.
}
unit Xml.Declarations;

{$mode objfpc}
{$H+}

interface

type
  TXmlDeclarationResult = (drComplete, drIncomplete, drError);

  TXmlDeclaration = record
    Version, Encoding: string;
    { '', 'yes' or 'no'. }
    Standalone: string;
  end;

{ Whether Text at Start begins a declaration ('<?xml' and white space). }
function StartsXmlDeclaration(const Text: string; Start: Integer): Boolean;
{ Reads the declaration at Start; Consumed is its length in bytes.
  drIncomplete when the text ends before '?>' (more may come); on
  drError, Error says why and ErrorOffset where (from Start). }
function ParseXmlDeclaration(const Text: string; Start: Integer; IsTextDeclaration: Boolean;
  out Declaration: TXmlDeclaration; out Consumed: Integer; out Error: string;
  out ErrorOffset: Integer): TXmlDeclarationResult;

implementation

uses
  Xml.Characters,
  Xml.Encodings;

function StartsXmlDeclaration(const Text: string; Start: Integer): Boolean;
begin
  Result := (Start + 5 <= Length(Text)) and (Copy(Text, Start, 5) = '<?xml') and IsXmlWhitespace(Text[Start + 5]);
end;

function IsVersionNumber(const Value: string): Boolean;
var
  Index: Integer;
begin
  if (Length(Value) < 3) or (Copy(Value, 1, 2) <> '1.') then
    Exit(False);
  for Index := 3 to Length(Value) do
    if not (Value[Index] in ['0'..'9']) then
      Exit(False);
  Result := True;
end;

function ParseXmlDeclaration(const Text: string; Start: Integer; IsTextDeclaration: Boolean;
  out Declaration: TXmlDeclaration; out Consumed: Integer; out Error: string;
  out ErrorOffset: Integer): TXmlDeclarationResult;
var
  Position, Finish, NameStart, ValueStart: Integer;
  Name, Value: string;
  Quote: Char;
  HadSpace: Boolean;
  Stage: Integer;

  function Fail(const Message: string): TXmlDeclarationResult;
  begin
    Error := Message;
    ErrorOffset := Position - Start;
    Result := drError;
  end;

begin
  Declaration.Version := '';
  Declaration.Encoding := '';
  Declaration.Standalone := '';
  Consumed := 0;
  Error := '';
  ErrorOffset := 0;
  { The end is looked for first: until it is there, more may come. }
  Finish := Pos('?>', Text, Start);
  if Finish = 0 then
    Exit(drIncomplete);
  Position := Start + 5;
  Stage := 0;
  while True do
  begin
    HadSpace := False;
    while (Position < Finish) and IsXmlWhitespace(Text[Position]) do
    begin
      Inc(Position);
      HadSpace := True;
    end;
    if Position >= Finish then
      Break;
    if not HadSpace then
      Exit(Fail('white space is needed between the declaration''s pseudo-attributes'));
    NameStart := Position;
    while (Position < Finish) and (Text[Position] in ['a'..'z', 'A'..'Z']) do
      Inc(Position);
    Name := Copy(Text, NameStart, Position - NameStart);
    while (Position < Finish) and IsXmlWhitespace(Text[Position]) do
      Inc(Position);
    if (Position >= Finish) or (Text[Position] <> '=') then
    begin
      if Name = '' then
        Exit(Fail('unexpected text in the XML declaration'));
      Exit(Fail('"=" expected after "' + Name + '" in the XML declaration'));
    end;
    Inc(Position);
    while (Position < Finish) and IsXmlWhitespace(Text[Position]) do
      Inc(Position);
    if (Position >= Finish) or not (Text[Position] in ['"', '''']) then
      Exit(Fail('a quoted value expected for "' + Name + '" in the XML declaration'));
    Quote := Text[Position];
    Inc(Position);
    ValueStart := Position;
    while (Position < Finish) and (Text[Position] <> Quote) do
      Inc(Position);
    if Position >= Finish then
      Exit(Fail('unterminated value in the XML declaration'));
    Value := Copy(Text, ValueStart, Position - ValueStart);
    Inc(Position);
    if Name = 'version' then
    begin
      if Stage > 0 then
        Exit(Fail('the version must come first in the XML declaration'));
      if not IsVersionNumber(Value) then
        Exit(Fail('the version "' + Value + '" is not 1.x'));
      Declaration.Version := Value;
      Stage := 1;
    end
    else if Name = 'encoding' then
    begin
      if Stage > 1 then
        Exit(Fail('the encoding must come before standalone in the XML declaration'));
      if not IsValidEncodingName(Value) then
        Exit(Fail('"' + Value + '" is not an encoding name'));
      Declaration.Encoding := Value;
      Stage := 2;
    end
    else if Name = 'standalone' then
    begin
      if IsTextDeclaration then
        Exit(Fail('a text declaration has no standalone'));
      if Stage > 2 then
        Exit(Fail('standalone is given twice in the XML declaration'));
      if (Value <> 'yes') and (Value <> 'no') then
        Exit(Fail('standalone must be "yes" or "no"'));
      Declaration.Standalone := Value;
      Stage := 3;
    end
    else
      Exit(Fail('"' + Name + '" does not belong in the XML declaration'));
  end;
  if IsTextDeclaration then
  begin
    if Declaration.Encoding = '' then
      Exit(Fail('a text declaration needs an encoding'));
  end
  else if Declaration.Version = '' then
    Exit(Fail('the XML declaration needs a version'));
  Consumed := Finish + 2 - Start;
  Result := drComplete;
end;

end.
