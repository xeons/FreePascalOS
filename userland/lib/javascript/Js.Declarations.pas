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

type
  { A class body's private names, with what each declares. }
  TJsPrivateNameEntry = record
    Name: UnicodeString;
    Flags: Word;
  end;
  TJsPrivateNames = array of TJsPrivateNameEntry;

{ Adds a private name declared by a class member with Flags
  (PropertyFlag...); False when the class declares it already, unless
  the two are a getter and a setter, both static or both not. }
function AddPrivateName(var Names: TJsPrivateNames; const Name: UnicodeString; Flags: Word): Boolean;

{ A lexical declaration of Name in Scope clashes with a var hoisted
  past the scope or with the catch parameter right around the block. }
function ClashesWithLexical(Scope: TJsScope; const Name: UnicodeString): Boolean;

{ Notes a var Name declared in Scope (or below it) on its way to its
  function's scope. }
procedure NoteHoistedVar(Scope: TJsScope; const Name: UnicodeString);

{ Where var declarations stop: a function's (script's, eval's) scope,
  or the body scope of a function with parameter expressions. }
function IsVarScope(Scope: TJsScope): Boolean; inline;

{ The scope Scope's var declarations go to. }
function VarScopeOf(Scope: TJsScope): TJsScope;

{ Name is a parameter of the function whose scope is Scope. }
function IsParameterOf(Scope: TJsScope; const Name: UnicodeString): Boolean;

{ Whether a parameter list has expressions (defaults, computed keys):
  the body then gets a var scope of its own. }
function HasParameterExpressions(Info: TJsFunctionInfo): Boolean;

{ The scope a sloppy eval's var declarations go to, from the eval's
  scope: the caller's function, function body or script scope. }
function EvalVariableScope(Scope: TJsScope): TJsScope;

{ Decides the block functions of FunctionScope's body (see above):
  those that are vars too get Node.B, a reference to the var in the
  function's scope (declared when it has none), resolved with the
  others. }
procedure DeclareBlockFunctionVars(FunctionScope: TJsScope; Arena: TJsAstArena);

{ The lexical names of a for-in/of head: declared after its
  expression, which sees them in their dead zone. }
procedure MarkLexicalsDeclaredAt(Scope: TJsScope; Position: Integer);
{ The parameters bound by Pattern count as initialized from Position
  on (those of a destructuring element from the end of that element):
  with parameter expressions, a parameter read before (in its own
  default or an earlier one) is in its dead zone. }
procedure MarkParametersInitialized(Scope: TJsScope; Pattern: TJsNode; Position: Integer);

{ Where an arrow's parameter (parsed as an expression) ends: after the
  last identifier in it. }
function ParameterEnd(Pattern: TJsNode): Integer;

{ The early errors of a function's parameter list known once its body
  is parsed (the body may make it strict): duplicate names (in strict
  code, with a non-simple list, or in arrows and methods), and in strict
  code eval, arguments and the strict reserved words as parameter or
  function names. The message, or '' when there is none. }
function ParameterListError(Info: TJsFunctionInfo): string;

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
  { A catch block's lexical names may not repeat its parameter's
    (catch (e) with let e in the block). }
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

function IsVarScope(Scope: TJsScope): Boolean;
begin
  Result := (Scope = Scope.FunctionScope) or Scope.IsFunctionBody;
end;

function VarScopeOf(Scope: TJsScope): TJsScope;
begin
  Result := Scope;
  while not IsVarScope(Result) do
    Result := Result.Parent;
end;

function PatternHasExpressions(Pattern: TJsNode): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Pattern = nil then
    Exit;
  case Pattern.Kind of
    nkAssignPattern:
      Result := True;
    nkArrayPattern:
      for Index := 0 to Pattern.Count - 1 do
        if PatternHasExpressions(Pattern.List[Index]) then
          Exit(True);
    nkObjectPattern:
      for Index := 0 to Pattern.Count - 1 do
        if Pattern.List[Index].Kind = nkRest then
        begin
          if PatternHasExpressions(Pattern.List[Index].A) then
            Exit(True);
        end
        else if ((Pattern.List[Index].Flags and PropertyFlagComputed) <> 0) or
          PatternHasExpressions(Pattern.List[Index].B) then
          Exit(True);
    nkRest:
      Result := PatternHasExpressions(Pattern.A);
  end;
end;

function HasParameterExpressions(Info: TJsFunctionInfo): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Info.ParameterCount - 1 do
    if PatternHasExpressions(Info.Parameters[Index]) then
      Exit(True);
  Result := False;
end;

function EvalVariableScope(Scope: TJsScope): TJsScope;
begin
  Result := VarScopeOf(Scope);
  while (Result.Kind = skEval) and (Result.Parent <> nil) do
    Result := VarScopeOf(Result.Parent);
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

function IsParameterOf(Scope: TJsScope; const Name: UnicodeString): Boolean;
var
  Existing: TJsVariable;
begin
  Existing := Scope.Find(Name);
  Result := (Existing <> nil) and (Existing.Kind = dkParameter);
end;

procedure DeclareBlockFunctionVars(FunctionScope: TJsScope; Arena: TJsAstArena);
var
  Index: Integer;
  Node, Reference: TJsNode;
  Name: UnicodeString;
  Existing: TJsVariable;
  IsFunction: Boolean;
begin
  IsFunction := ((FunctionScope.Kind = skFunction) or FunctionScope.IsFunctionBody) and (FunctionScope.Func <> nil);
  for Index := 0 to High(FunctionScope.BlockFunctions) do
  begin
    Node := FunctionScope.BlockFunctions[Index];
    Name := Node.A.Text;
    if BlockedOnTheWay(Node.Scope, FunctionScope, Name) then
      Continue;
    Existing := FunctionScope.Find(Name);
    if (Existing <> nil) and (Existing.IsLexical or (Existing.Kind = dkParameter)) then
      Continue;
    if (Existing = nil) and FunctionScope.IsFunctionBody and IsParameterOf(FunctionScope.Parent, Name) then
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

function AddPrivateName(var Names: TJsPrivateNames; const Name: UnicodeString; Flags: Word): Boolean;
const
  Accessors = PropertyFlagGetter or PropertyFlagSetter;
var
  Index: Integer;
  Existing: Word;
begin
  for Index := 0 to High(Names) do
    if Names[Index].Name = Name then
    begin
      Existing := Names[Index].Flags;
      if ((Existing and PropertyFlagStatic) <> (Flags and PropertyFlagStatic)) or
        ((Existing and Accessors) = 0) or ((Flags and Accessors) = 0) or
        ((Existing and Accessors and Flags) <> 0) then
        Exit(False);
      Names[Index].Flags := Existing or Flags;
      Exit(True);
    end;
  SetLength(Names, Length(Names) + 1);
  Names[High(Names)].Name := Name;
  Names[High(Names)].Flags := Flags;
  Result := True;
end;

procedure MarkLexicalsDeclaredAt(Scope: TJsScope; Position: Integer);
var
  Index: Integer;
begin
  for Index := 0 to Scope.VariableCount - 1 do
    if Scope.Variables[Index].IsLexical then
      Scope.Variables[Index].DeclarationStart := Position;
end;

{ Where a pattern element's binding is done: after its last identifier
  (its default's included), no later than the whole pattern's. }
function ElementEnd(Element: TJsNode; Position: Integer): Integer;
begin
  Result := ParameterEnd(Element);
  if (Result <= 0) or (Result > Position) then
    Result := Position;
end;

procedure MarkParametersInitialized(Scope: TJsScope; Pattern: TJsNode; Position: Integer);
var
  Index: Integer;
  Variable: TJsVariable;
begin
  if Pattern = nil then
    Exit;
  case Pattern.Kind of
    nkIdentifier:
      begin
        Variable := Scope.Find(Pattern.Text);
        if (Variable <> nil) and (Variable.Kind = dkParameter) then
          Variable.DeclarationStart := Position;
      end;
    { Each element's names are bound once that element is done (its
      default evaluated): a later element's default may read them. }
    nkArrayPattern:
      for Index := 0 to Pattern.Count - 1 do
        MarkParametersInitialized(Scope, Pattern.List[Index], ElementEnd(Pattern.List[Index], Position));
    nkObjectPattern:
      for Index := 0 to Pattern.Count - 1 do
        if Pattern.List[Index].Kind = nkRest then
          MarkParametersInitialized(Scope, Pattern.List[Index].A, ElementEnd(Pattern.List[Index], Position))
        else
          MarkParametersInitialized(Scope, Pattern.List[Index].B, ElementEnd(Pattern.List[Index], Position));
    nkAssignPattern, nkRest:
      MarkParametersInitialized(Scope, Pattern.A, Position);
  end;
end;

function ParameterEnd(Pattern: TJsNode): Integer;
var
  Index, Inner: Integer;
begin
  Result := 0;
  if Pattern = nil then
    Exit;
  if Pattern.Kind = nkIdentifier then
    Exit(Trunc(Pattern.Number) + Length(Pattern.Text));
  { A nested function's body is its own. }
  if Pattern.Kind = nkFunction then
    Exit;
  Result := ParameterEnd(Pattern.A);
  Inner := ParameterEnd(Pattern.B);
  if Inner > Result then
    Result := Inner;
  Inner := ParameterEnd(Pattern.C);
  if Inner > Result then
    Result := Inner;
  Inner := ParameterEnd(Pattern.D);
  if Inner > Result then
    Result := Inner;
  for Index := 0 to Pattern.Count - 1 do
  begin
    Inner := ParameterEnd(Pattern.List[Index]);
    if Inner > Result then
      Result := Inner;
  end;
end;

procedure CollectBoundNames(Pattern: TJsNode; var Names: TJsNameArray);
var
  Index: Integer;
begin
  if Pattern = nil then
    Exit;
  case Pattern.Kind of
    nkIdentifier:
      begin
        SetLength(Names, Length(Names) + 1);
        Names[High(Names)] := Pattern.Text;
      end;
    nkArrayPattern:
      for Index := 0 to Pattern.Count - 1 do
        CollectBoundNames(Pattern.List[Index], Names);
    nkObjectPattern:
      for Index := 0 to Pattern.Count - 1 do
        if Pattern.List[Index].Kind = nkRest then
          CollectBoundNames(Pattern.List[Index].A, Names)
        else
          CollectBoundNames(Pattern.List[Index].B, Names);
    nkAssignPattern, nkRest:
      CollectBoundNames(Pattern.A, Names);
  end;
end;

function IsStrictOnlyReserved(const Name: UnicodeString): Boolean;
begin
  Result := (Name = 'eval') or (Name = 'arguments') or (Name = 'implements') or (Name = 'interface') or
    (Name = 'let') or (Name = 'package') or (Name = 'private') or (Name = 'protected') or (Name = 'public') or
    (Name = 'static') or (Name = 'yield');
end;

function ParameterListError(Info: TJsFunctionInfo): string;
var
  Names: TJsNameArray;
  Index, Other: Integer;
  UniqueNames: Boolean;
begin
  Result := '';
  Names := nil;
  for Index := 0 to Info.ParameterCount - 1 do
    CollectBoundNames(Info.Parameters[Index], Names);
  UniqueNames := Info.IsStrict or not Info.HasSimpleParameters or (Info.Kind <> fkNormal);
  if UniqueNames then
    for Index := 1 to High(Names) do
      for Other := 0 to Index - 1 do
        if Names[Index] = Names[Other] then
          Exit('Duplicate parameter name not allowed in this context');
  if not Info.IsStrict then
    Exit;
  for Index := 0 to High(Names) do
    if IsStrictOnlyReserved(Names[Index]) then
      Exit('Unexpected eval or arguments in strict mode');
  if (Info.Kind = fkNormal) and IsStrictOnlyReserved(Info.Name) then
    Exit('Unexpected eval or arguments in strict mode');
end;

initialization
  NoteCodeShapingUnit('Js.Declarations', {$I %DATE%} + ' ' + {$I %TIME%});
end.
