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
  The namespace bindings in scope while a document is read: a stack of
  prefix to URI bindings, marked per open element so that an end tag
  drops the declarations its start tag made. The prefix "xml" is
  always bound; "" stands for the default namespace, bound to "" when
  undeclared.
}
unit Xml.Namespaces;

{$mode objfpc}
{$H+}

interface

uses
  Xml.Characters;

type
  TXmlNamespaceBinding = record
    Prefix, Uri: string;
  end;
  TXmlNamespaceBindings = array of TXmlNamespaceBinding;

  TXmlNamespaceScope = class
  private
    FBindings: TXmlNamespaceBindings;
    FCount: Integer;
    FMarks: array of Integer;
    FMarkCount: Integer;
  public
    constructor Create;
    procedure PushElement;
    procedure PopElement;
    procedure Declare(const Prefix, Uri: string);
    { False when Prefix is not bound ("" is always: to "" when the
      default namespace was not declared). }
    function Lookup(const Prefix: string; out Uri: string): Boolean;
    { A prefix bound to Uri now, '' when none (or the default). }
    function LookupPrefix(const Uri: string; out Prefix: string): Boolean;
    { The bindings in scope, the innermost of each prefix, without the
      undeclared default. }
    function InScope: TXmlNamespaceBindings;
    { The declarations the innermost element made. }
    function DeclaredByCurrent: TXmlNamespaceBindings;
  end;

implementation

constructor TXmlNamespaceScope.Create;
begin
  inherited Create;
  Declare('xml', XmlNamespaceUri);
end;

procedure TXmlNamespaceScope.PushElement;
begin
  if FMarkCount = Length(FMarks) then
    SetLength(FMarks, FMarkCount * 2 + 8);
  FMarks[FMarkCount] := FCount;
  Inc(FMarkCount);
end;

procedure TXmlNamespaceScope.PopElement;
begin
  if FMarkCount = 0 then
    Exit;
  Dec(FMarkCount);
  while FCount > FMarks[FMarkCount] do
  begin
    Dec(FCount);
    FBindings[FCount].Prefix := '';
    FBindings[FCount].Uri := '';
  end;
end;

procedure TXmlNamespaceScope.Declare(const Prefix, Uri: string);
begin
  if FCount = Length(FBindings) then
    SetLength(FBindings, FCount * 2 + 8);
  FBindings[FCount].Prefix := Prefix;
  FBindings[FCount].Uri := Uri;
  Inc(FCount);
end;

function TXmlNamespaceScope.Lookup(const Prefix: string; out Uri: string): Boolean;
var
  Index: Integer;
begin
  for Index := FCount - 1 downto 0 do
    if FBindings[Index].Prefix = Prefix then
    begin
      Uri := FBindings[Index].Uri;
      Exit((Uri <> '') or (Prefix = ''));
    end;
  Uri := '';
  Result := Prefix = '';
end;

function TXmlNamespaceScope.LookupPrefix(const Uri: string; out Prefix: string): Boolean;
var
  Index: Integer;
  Bound: string;
begin
  for Index := FCount - 1 downto 0 do
    if FBindings[Index].Uri = Uri then
    begin
      Prefix := FBindings[Index].Prefix;
      { Only if no later declaration hides it. }
      if Lookup(Prefix, Bound) and (Bound = Uri) then
        Exit(True);
    end;
  Prefix := '';
  Result := False;
end;

function TXmlNamespaceScope.InScope: TXmlNamespaceBindings;
var
  Index, Other, Count: Integer;
  Hidden: Boolean;
begin
  Result := nil;
  Count := 0;
  for Index := FCount - 1 downto 0 do
  begin
    Hidden := False;
    for Other := Index + 1 to FCount - 1 do
      if FBindings[Other].Prefix = FBindings[Index].Prefix then
      begin
        Hidden := True;
        Break;
      end;
    if Hidden or (FBindings[Index].Uri = '') then
      Continue;
    SetLength(Result, Count + 1);
    Result[Count] := FBindings[Index];
    Inc(Count);
  end;
end;

function TXmlNamespaceScope.DeclaredByCurrent: TXmlNamespaceBindings;
var
  Index, Start: Integer;
begin
  Result := nil;
  if FMarkCount = 0 then
    Start := 0
  else
    Start := FMarks[FMarkCount - 1];
  SetLength(Result, FCount - Start);
  for Index := Start to FCount - 1 do
    Result[Index - Start] := FBindings[Index];
end;

end.
