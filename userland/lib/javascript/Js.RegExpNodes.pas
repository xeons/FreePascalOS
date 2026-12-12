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
  Regular expressions: the syntax tree the parser (Js.RegExpParser)
  builds and the code generator (Js.RegExpCodeGenerator) compiles.
}
unit Js.RegExpNodes;

{$mode objfpc}{$H+}

interface

type
  TRxNodeKind = (rnEmpty, rnChar, rnAny, rnClass, rnSequence, rnAlternation, rnGroup, rnRepeat, rnLineStart,
    rnLineEnd, rnWordBoundary, rnBackReference, rnNamedBackReference, rnLook);

  TRxNode = class
  public
    Kind: TRxNodeKind;
    Code: LongWord;
    ClassIndex: Integer;
    Children: array of TRxNode;
    { A capturing group's number (-1 for a non-capturing group), a back
      reference's group. }
    Group: Integer;
    Minimum, Maximum: Integer;
    Greedy: Boolean;
    Negated: Boolean;
    LookKind: Integer;
    Name: UnicodeString;
    { The flags in force where the node is (modifiers change them):
      i for characters, back references and \b; m for ^ and $; s for
      the dot. }
    IgnoreCase: Boolean;
    Multiline: Boolean;
    DotAll: Boolean;
    destructor Destroy; override;
    procedure Add(Child: TRxNode);
  end;

function NewNode(Kind: TRxNodeKind): TRxNode;

implementation

function NewNode(Kind: TRxNodeKind): TRxNode;
begin
  Result := TRxNode.Create;
  Result.Kind := Kind;
  Result.ClassIndex := -1;
  Result.Group := -1;
end;

destructor TRxNode.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(Children) do
    Children[Index].Free;
  inherited Destroy;
end;

procedure TRxNode.Add(Child: TRxNode);
begin
  SetLength(Children, Length(Children) + 1);
  Children[High(Children)] := Child;
end;

end.
