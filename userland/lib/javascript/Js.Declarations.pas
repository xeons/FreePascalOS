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
  The declaration rules that need more than the declaration at hand:
  a lexical declaration against the vars hoisted past its block, and
  the sloppy block functions that are also vars of their function
  (Annex B.3.2: web legacy).

  A function declared in a block is lexical in the block. In sloppy
  code, when a var of its name could be declared at the function's top
  level without an early error (no lexical binding of the name on the
  way out, not a parameter, not arguments), the function also has such
  a var (undefined until the declaration is evaluated, unless the
  function has a binding of that name already), and evaluating the
  declaration copies the block's binding into it. The lexical
  declarations that block it may come after the block function, so
  this is decided when the function's (script's, eval's) body has been
  parsed. Direct eval code also looks at the scopes around the call
  (EvalDeclarationInstantiation): any binding of the name between the
  eval and the var scope, other than a with object's, leaves the
  function out.
}
unit Js.Declarations;

{$mode objfpc}{$H+}

interface

uses
  Js.Ast;

{ A lexical declaration of Name in Scope clashes with a var hoisted
  past the scope or with the catch parameter right around the block. }
function ClashesWithLexical(Scope: TJsScope; const Name: UnicodeString): Boolean;

{ Notes a var Name declared in Scope (or below it) on its way to its
  function's scope. }
procedure NoteHoistedVar(Scope: TJsScope; const Name: UnicodeString);

{ The scope a sloppy eval's var declarations go to, from the eval's
  scope: the caller's function or script scope. }
function EvalVariableScope(Scope: TJsScope): TJsScope;

{ Decides the block functions of FunctionScope's body (see above):
  those that are vars too get Node.B, a reference to the var in the
  function's scope (declared when it has none), resolved with the
  others. }
procedure DeclareBlockFunctionVars(FunctionScope: TJsScope; Arena: TJsAstArena);

implementation

uses
  Js.Bytecode;

function ClashesWithLexical(Scope: TJsScope; const Name: UnicodeString): Boolean;
var
  Index: Integer;
  Parameter: TJsVariable;
begin
  for Index := 0 to High(Scope.HoistedVarNames) do
    if Scope.HoistedVarNames[Index] = Name then
      Exit(True);
  { catch (e) { let e; }: the block's names may not repeat the
    parameter's. }
  if (Scope.Kind = skBlock) and (Scope.Parent <> nil) and (Scope.Parent.Kind = skCatch) then
  begin
    Parameter := Scope.Parent.Find(Name);
    if (Parameter <> nil) and (Parameter.Kind <> dkImplicit) then
      Exit(True);
  end;
  Result := False;
end;

procedure NoteHoistedVar(Scope: TJsScope; const Name: UnicodeString);
var
  Index: Integer;
begin
  for Index := 0 to High(Scope.HoistedVarNames) do
    if Scope.HoistedVarNames[Index] = Name then
      Exit;
  SetLength(Scope.HoistedVarNames, Length(Scope.HoistedVarNames) + 1);
  Scope.HoistedVarNames[High(Scope.HoistedVarNames)] := Name;
end;

function EvalVariableScope(Scope: TJsScope): TJsScope;
begin
  Result := Scope.FunctionScope;
  while (Result.Kind = skEval) and (Result.Parent <> nil) do
    Result := Result.Parent.FunctionScope;
end;

{ Between the block and the function: a binding of the name other than
  a plain catch parameter's would clash with a var. }
function BlockedOnTheWay(Block, FunctionScope: TJsScope; const Name: UnicodeString): Boolean;
var
  Walk: TJsScope;
  Existing: TJsVariable;
begin
  Walk := Block.Parent;
  while (Walk <> nil) and (Walk <> FunctionScope) do
  begin
    Existing := Walk.Find(Name);
    if (Existing <> nil) and Existing.BlocksVar then
      Exit(True);
    Walk := Walk.Parent;
  end;
  Result := False;
end;

{ Around a direct eval's code, up to the caller's var scope: any
  binding but a with object's (and the var scope's own vars and
  parameters) leaves the function out. }
function BlockedAroundEval(EvalScope: TJsScope; const Name: UnicodeString): Boolean;
var
  Walk, VariableScope: TJsScope;
  Existing: TJsVariable;
begin
  VariableScope := EvalVariableScope(EvalScope);
  Walk := EvalScope.Parent;
  while Walk <> nil do
  begin
    Existing := Walk.Find(Name);
    if Walk = VariableScope then
      Exit((Existing <> nil) and Existing.IsLexical);
    if (Existing <> nil) and (Existing.Kind <> dkImplicit) then
      Exit(True);
    Walk := Walk.Parent;
  end;
  Result := False;
end;

procedure DeclareBlockFunctionVars(FunctionScope: TJsScope; Arena: TJsAstArena);
var
  Index: Integer;
  Node, Reference: TJsNode;
  Name: UnicodeString;
  Existing: TJsVariable;
  IsFunction: Boolean;
begin
  IsFunction := (FunctionScope.Kind = skFunction) and (FunctionScope.Func <> nil);
  for Index := 0 to High(FunctionScope.BlockFunctions) do
  begin
    Node := FunctionScope.BlockFunctions[Index];
    Name := Node.A.Text;
    if BlockedOnTheWay(Node.Scope, FunctionScope, Name) then
      Continue;
    Existing := FunctionScope.Find(Name);
    if (Existing <> nil) and (Existing.IsLexical or (Existing.Kind = dkParameter)) then
      Continue;
    { A function's arguments stays its arguments object. }
    if IsFunction and (Name = 'arguments') then
      Continue;
    if (FunctionScope.Kind = skEval) and (FunctionScope.Parent <> nil) and
      BlockedAroundEval(FunctionScope, Name) then
      Continue;
    if Existing = nil then
    begin
      Existing := FunctionScope.Declare(Name, dkVar, Trunc(Node.A.Number));
      Existing.IsAnnexB := True;
    end;
    Reference := Arena.NewNode(nkIdentifier, Node.A.Line, Node.A.Column);
    Reference.Text := Name;
    Reference.Number := Node.A.Number;
    FunctionScope.AddReference(Reference);
    Node.B := Reference;
  end;
  FunctionScope.BlockFunctions := nil;
end;

initialization
  NoteCodeShapingUnit('Js.Declarations', {$I %DATE%} + ' ' + {$I %TIME%});
end.
