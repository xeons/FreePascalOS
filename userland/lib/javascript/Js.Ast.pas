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
  The syntax tree the parser builds and the compiler walks, and the
  scopes in it.

  One node class serves every construct: a kind, an operator, up to
  four children (A..D), a list, a name, a number or text, flags and the
  source position. What the fields mean per kind is written at the
  kind.

  Scopes are made while parsing: every function, block, catch clause,
  class body and for-loop head with lexical declarations gets one, the
  declarations go into it, and every identifier the parser meets is
  recorded as a reference in the scope it appears in. When the whole
  program is parsed, Js.Scopes resolves each reference to its variable,
  marks the variables an inner function uses as captured (they then
  live in an environment instead of a register) and gives every
  variable its place.
}
unit Js.Ast;

{$mode objfpc}{$H+}

interface

uses
  Js.Lexer,
  Js.NodePool;

type
  TJsNodeKind = (
    { Expressions }
    nkNumber,          { Number }
    nkBigInt,          { Text: digits, Number: radix }
    nkString,          { Text }
    nkTemplate,        { List: pieces (nkString, Raw in Name) and expressions alternating }
    nkTaggedTemplate,  { A: tag, B: nkTemplate }
    nkRegExp,          { Text: body, Name: flags }
    nkIdentifier,      { Text: name; Variable after resolution }
    nkThis,
    nkSuperMember,     { A: property expression (computed) or nil; Text: name }
    nkSuperCall,       { List: arguments }
    nkNull, nkTrue, nkFalse,
    nkArray,           { List: elements (nkHole, nkSpread) }
    nkObject,          { List: nkProperty }
    nkProperty,        { A: key, B: value; Flags }
    nkFunction,        { Func: the function }
    nkClass,           { Text: name; A: heritage; List: members (nkClassMember); B: binding identifier }
    nkClassMember,     { A: key, B: value (function / field initializer); Flags }
    nkUnary,           { Op, A }
    nkUpdate,          { Op (++ / --), A; Flags: prefix }
    nkBinary,          { Op, A, B }
    nkLogical,         { Op (&&, ||, ??), A, B }
    nkAssign,          { Op (= or compound), A: target, B: value }
    nkConditional,     { A ? B : C }
    nkCall,            { A: callee, List: arguments; Flags: optional }
    nkNew,             { A: callee, List: arguments }
    nkMember,          { A: object; B: property (computed) or nil; Text: name; Flags }
    nkOptionalChain,   { A: the chain: where an optional link short-circuits to }
    nkSequence,        { List }
    nkSpread,          { A }
    nkYield,           { A (or nil); Flags: delegate }
    nkAwait,           { A }
    nkNewTarget,
    nkImportMeta,
    nkHole,
    nkPrivateName,     { Text }
    nkPrivateIn,       { Text: private name, B: object }
    nkArrayPattern,    { List: targets (nkHole, nkRest, nkAssignPattern...) }
    nkObjectPattern,   { List: nkProperty (A key, B target), nkRest }
    nkAssignPattern,   { A: target, B: default }
    nkRest,            { A: target }
    nkDynamicImport,   { A }
    { Statements }
    nkProgram,         { List; Scope }
    nkVariables,       { List: nkDeclarator; Flags: DeclarationKind, and VariablesFlagUsing... }
    nkDeclarator,      { A: target, B: initializer }
    nkExpressionStatement, { A }
    nkBlock,           { List; Scope }
    nkEmpty,
    nkIf,              { A test, B consequent, C alternate }
    nkFor,             { A init, B test, C update, D body; Scope }
    nkForIn,           { A left, B right, D body; Scope }
    nkForOf,           { A left, B right, D body; Scope; Flags: await }
    nkWhile,           { A test, D body }
    nkDoWhile,         { D body, A test }
    nkContinue,        { Text: label }
    nkBreak,           { Text: label }
    nkReturn,          { A }
    nkThrow,           { A }
    nkTry,             { A block, B catch parameter, C catch block, D finally; Scope: catch scope }
    nkSwitch,          { A discriminant, List: nkCase; Scope }
    nkCase,            { A test (nil: default), List: statements }
    nkLabeled,         { Text: label, A: statement }
    nkDebugger,
    nkFunctionDeclaration, { Func; A: the binding identifier; B: a sloppy block
                           function's reference to the var it also sets (Annex B) }
    nkClassDeclaration,    { as nkClass }
    nkWith,            { A object, B body }
    nkImport,          { unused: imports are entries of the module syntax }
    nkExport);         { export default expression: A; Variable: the *default* binding }

  TJsDeclarationKind = (dkVar, dkLet, dkConst, dkFunction, dkParameter, dkClass,
    dkCatch, dkImplicit, dkClassInner, dkImport);

  TJsScope = class;
  TJsFunctionInfo = class;
  TJsNameArray = array of UnicodeString;
  TJsVariable = class;

  { The small fields come first, packed (a bundle's tree has a million
    nodes). }
  TJsNode = class
  public
    Kind: TJsNodeKind;
    Op: TJsTokenKind;
    Flags: Word;
    Line: Integer;
    Column: Integer;
    Count: Integer;
    A, B, C, D: TJsNode;
    List: array of TJsNode;
    Text: UnicodeString;
    Name: UnicodeString;
    Number: Double;
    Scope: TJsScope;
    Func: TJsFunctionInfo;
    { An identifier's variable (nil: a global by name). }
    Variable: TJsVariable;
    { An identifier inside with statements or below a function with a
      sloppy direct eval: the objects (variables holding them, innermost
      first) to look the name up in before Variable. }
    DynamicScopes: array of TJsVariable;
    procedure Add(Node: TJsNode);
    { Frees what the node holds: its strings and arrays (every managed
      field above). The node itself lives in its arena's memory. }
    procedure ReleaseFields; inline;
  end;

  TJsVariable = class
  public
    Name: UnicodeString;
    Kind: TJsDeclarationKind;
    Scope: TJsScope;
    { Used by a function nested deeper than the declaring one. }
    Captured: Boolean;
    { Register (not captured) or environment slot (captured). }
    Index: Integer;
    { Position of the declaration, for the temporal dead zone. }
    DeclarationStart: Integer;
    { Var bindings declared by sloppy block functions (Annex B). }
    IsAnnexB: Boolean;
    { A block's binding of a plain (not async, not generator) function:
      sloppy code may declare it again in the same block (B.3.2.4). }
    IsPlainBlockFunction: Boolean;
    { A declaration of a script's top level: a property of the global
      object or a binding of the global lexical environment, by name. }
    IsGlobal: Boolean;
    function IsLexical: Boolean;
    { A block's binding a var of the same name may not pass: lexical
      declarations, block functions and a catch clause's destructured
      parameters (a plain catch parameter lets vars through, B.3.4). }
    function BlocksVar: Boolean;
  end;

  TJsScopeKind = (skScript, skFunction, skBlock, skCatch, skClass, skFor, skSwitch, skEval, skModule);

  { Where a scope rebuilt around lazily compiled code (or a direct eval)
    finds the variables of the scope it stands for, by name, when they
    are first looked for (Js.EvalScopes): a bundle's top level scope has
    thousands, and a function uses a few. }
  TJsScopeBacking = class
  public
    { Declares (TJsScope.DeclareRestored) and returns the variable Name
      of the scope Scope stands for; nil when it has none. }
    function Restore(Scope: TJsScope; const Name: UnicodeString): TJsVariable; virtual; abstract;
  end;

  TJsScope = class
  public
    Kind: TJsScopeKind;
    Parent: TJsScope;
    { The function (or script) this scope belongs to. }
    FunctionScope: TJsScope;
    Func: TJsFunctionInfo;
    Variables: array of TJsVariable;
    VariableCount: Integer;
    References: array of TJsNode;
    ReferenceCount: Integer;
    Children: array of TJsScope;
    ChildCount: Integer;
    { Captured variables need an environment made when the scope is
      entered. }
    EnvironmentSize: Integer;
    { The environment exists before the code runs (a module's, made when
      the module is linked): entering the scope makes none. }
    EnvironmentProvided: Boolean;
    { A with statement's scope: the variable holding its object. }
    WithVariable: TJsVariable;
    { A class's scope: where the class's source text starts and ends
      (Function.prototype.toString of the class, also when the class has
      no constructor of its own). }
    ClassSourceStart: Integer;
    ClassSourceFinish: Integer;
    { A class's scope: where its heritage (extends ...) is, which sees
      the private names around the class, not the class's own. }
    HeritageStart: Integer;
    HeritageFinish: Integer;
    { The body of a function whose parameter list has expressions: a
      block scope of its own that the body's var declarations go to
      (FunctionDeclarationInstantiation's separate var environment),
      so closures in the parameters do not see them. }
    IsFunctionBody: Boolean;
    { A direct eval can see the scope's bindings by name: they all live
      in its environment. }
    EvalExposed: Boolean;
    { A direct eval call is among the references. }
    HasDirectEval: Boolean;
    { using declarations are in it: its resources are disposed when it
      is left; await using ones are disposed asynchronously. }
    DisposesResources: Boolean;
    DisposesAsynchronously: Boolean;
    { The cell describing the scope for the code compiled later inside
      it (Js.EvalScopes' TJsEvalChain, made once; nil again when the
      scope declares or removes a variable). }
    Snapshot: TObject;
    { The variables not declared yet (nil: all are). }
    Backing: TJsScopeBacking;
    { A block-like scope: the names of the var declarations inside it
      (hoisted past it), which its lexical declarations may not take. }
    HoistedVarNames: array of UnicodeString;
    { A function, script or eval scope: its sloppy block functions
      (nkFunctionDeclaration, Scope: the block declaring it), which
      may also be vars of the function (Annex B.3.2), decided once the
      whole body is parsed (Js.Declarations). }
    BlockFunctions: array of TJsNode;
  private
    { Name lookup for a scope with many variables (a bundle's top level
      holds thousands): open addressing, slot = variable index + 1 (0:
      empty), covering Variables[0..FIndexedCount - 1]. }
    FNameSlots: array of Integer;
    FIndexedCount: Integer;
    procedure IndexVariable(Index: Integer);
    procedure UpdateNameIndex;
  public
    procedure RemoveVariable(Variable: TJsVariable);
    { The scope's environment, at run time, is pushed on entry. }
    function HasEnvironment: Boolean; inline;
    function Find(const Name: UnicodeString): TJsVariable;
    function Declare(const Name: UnicodeString; DeclarationKind: TJsDeclarationKind; Start: Integer): TJsVariable;
    { A variable from the scope's Backing (the Snapshot stays). }
    function DeclareRestored(const Name: UnicodeString; DeclarationKind: TJsDeclarationKind): TJsVariable;
    procedure AddReference(Node: TJsNode);
    procedure AddChild(Scope: TJsScope);
    { Marks the direct eval calls among the references (all made while
      the function's parameters were parsed) as in the parameters. }
    procedure MarkParameterEvals;
    destructor Destroy; override;
  end;

  TJsFunctionKind = (fkNormal, fkArrow, fkMethod, fkGetter, fkSetter, fkClassConstructor,
    fkDerivedConstructor, fkClassFieldInitializer, fkScript, fkModule);

  TJsModuleSyntax = class;

  TJsFunctionInfo = class
  public
    Name: UnicodeString;
    Kind: TJsFunctionKind;
    IsAsync: Boolean;
    IsGenerator: Boolean;
    IsStrict: Boolean;
    IsExpression: Boolean;
    Parameters: array of TJsNode;
    ParameterCount: Integer;
    { The expected argument count (parameters before the first default or rest). }
    Length: Integer;
    HasSimpleParameters: Boolean;
    Body: array of TJsNode;
    BodyCount: Integer;
    { An arrow's expression body. }
    ExpressionBody: TJsNode;
    Scope: TJsScope;
    { The binding of a named function expression's own name. }
    SelfVariable: TJsVariable;
    { The body's var scope when the parameters have expressions (nil:
      the function's scope). }
    BodyScope: TJsScope;
    { Implicit variables. }
    ThisVariable: TJsVariable;
    ArgumentsVariable: TJsVariable;
    NewTargetVariable: TJsVariable;
    HomeVariable: TJsVariable;
    FunctionVariable: TJsVariable;
    UsesArguments: Boolean;
    UsesThis: Boolean;
    UsesSuper: Boolean;
    UsesNewTarget: Boolean;
    ContainsDirectEval: Boolean;
    { A sloppy function with a direct eval: the variable holding the
      object the eval's var declarations go to. }
    EvalVarsVariable: TJsVariable;
    SourceStart: Integer;
    SourceFinish: Integer;
    { Where the body's braces are (the Function constructor checks its
      pieces ended where they were put). }
    BodyOpen, BodyClose: Integer;
    Line: Integer;
    Column: Integer;
    { Where the parameter list starts (a lazy function is parsed again
      from there when first called). }
    ParametersStart: Integer;
    ParametersLine: Integer;
    ParametersColumn: Integer;
    { Private names appear in it (it needs its class's private scope:
      not compiled lazily). }
    UsesPrivateNames: Boolean;
    { A function expression right inside parentheses, (function ...):
      compiled eagerly, as it is most likely called at once. }
    InParentheses: Boolean;
    { A lazy function's nodes were freed once it was parsed (only the
      references its scopes resolve are kept): it can only be compiled
      lazily, from its source. }
    BodyDiscarded: Boolean;
    { Class constructors: the class's field initializers. }
    FieldInitializer: TJsNode;
    ClassNode: TJsNode;
    { A module: its imports and exports. }
    ModuleSyntax: TJsModuleSyntax;
    destructor Destroy; override;
  end;

  { A module request: the specifier and whether it asks for JSON
    (with type "json"); Unsupported is the error of an attribute this
    host does not support ('' when there is none), thrown when the
    module's requests are loaded. }
  TJsModuleRequestEntry = record
    Specifier: UnicodeString;
    Json: Boolean;
    Unsupported: UnicodeString;
  end;

  { import ImportName as LocalName from Request; ImportName '*' with
    IsNamespace for import * as LocalName. }
  TJsImportEntry = record
    Request: Integer;
    ImportName: UnicodeString;
    IsNamespace: Boolean;
    LocalName: UnicodeString;
    Variable: TJsVariable;
  end;

  { An export: of a local binding (Request -1, LocalName, Variable), or
    of what another module exports (Request, ImportName; IsNamespace
    for export * as ExportName). }
  TJsExportEntry = record
    ExportName: UnicodeString;
    Request: Integer;
    ImportName: UnicodeString;
    IsNamespace: Boolean;
    LocalName: UnicodeString;
    Variable: TJsVariable;
    Line: Integer;
    Column: Integer;
  end;

  TJsModuleSyntax = class
  public
    Requests: array of TJsModuleRequestEntry;
    Imports: array of TJsImportEntry;
    LocalExports: array of TJsExportEntry;
    IndirectExports: array of TJsExportEntry;
    { export * from: the requests. }
    StarExports: array of Integer;
    { The request for Specifier (made the first time). }
    function AddRequest(const Request: TJsModuleRequestEntry): Integer;
    function AddImport(Request: Integer; const ImportName, LocalName: UnicodeString; IsNamespace: Boolean;
      Variable: TJsVariable): Integer;
    function HasExport(const Name: UnicodeString): Boolean;
    procedure AddExport(const Entry: TJsExportEntry);
  end;

  { Owns every node and scope made for one compilation. Nodes are made
  in order in pooled memory (Js.NodePool), and the most recent can be
  released together: a lazily compiled function's body, once checked. }
  TJsAstArena = class
  private
    FNodes: TJsSlotPool;
    { Nodes kept apart from the tree, never released before the arena:
      the references a released body leaves in its scopes. }
    FReferences: TJsSlotPool;
    FObjects: array of TObject;
    FObjectCount: Integer;
    function GetNodeCount: Integer; inline;
  public
    constructor Create;
    destructor Destroy; override;
    function NewNode(Kind: TJsNodeKind; Line, Column: Integer): TJsNode;
    { A node that stays when the tree around it is released. }
    function NewReferenceNode(Kind: TJsNodeKind; Line, Column: Integer): TJsNode;
    procedure Own(Item: TObject);
    { Frees the nodes made since Mark (a NodeCount); nothing may point
      to them any more. }
    procedure ReleaseNodes(Mark: Integer);
    property NodeCount: Integer read GetNodeCount;
  end;

const
  { Functions with less source than this are compiled at once. }
  LazySourceLength = 64;

{ A function compiled when first called: its body was parsed (early
  errors checked, its free variables marked captured), but it gets no
  bytecode until then. Not for class constructors and field
  initializers, functions using private names, short ones, or ones
  right inside parentheses (an IIFE, called at once anyway). }
function CompilesLazily(Info: TJsFunctionInfo): Boolean;

const
  { nkProperty / nkClassMember flags }
  PropertyFlagComputed = 1;
  PropertyFlagShorthand = 2;
  PropertyFlagMethod = 4;
  PropertyFlagGetter = 8;
  PropertyFlagSetter = 16;
  PropertyFlagSpread = 32;
  PropertyFlagStatic = 64;
  PropertyFlagField = 128;
  PropertyFlagPrivate = 256;
  PropertyFlagStaticBlock = 512;
  PropertyFlagProto = 1024;
  { nkMember / nkCall flags }
  MemberFlagComputed = 1;
  MemberFlagOptional = 2;
  MemberFlagPrivate = 4;
  { nkCall: eval(...), a direct eval when eval is the intrinsic }
  CallFlagDirectEval = 8;
  { nkCall: a direct eval in a function's parameter list }
  CallFlagInParameters = 16;
  { A line break before the arguments (async then a new line: a call,
    never an arrow's head). }
  CallFlagNewlineBefore = 32;
  { nkUpdate }
  UpdateFlagPrefix = 1;
  { nkYield }
  YieldFlagDelegate = 1;
  { nkForOf }
  ForFlagAwait = 1;
  { nkFunction: parenthesized (for the name inference rules) }
  NodeFlagParenthesized = 2048;
  { An array or object literal with a comma after a spread element:
    not a pattern (a rest element is last, with no comma after it). }
  LiteralFlagCommaAfterSpread = 4096;
  { nkVariables: the declaration kind in the low byte; using and await
    using declarations (constants) add one of these. }
  VariablesKindMask = $FF;
  VariablesFlagUsing = $100;
  VariablesFlagAwaitUsing = $200;

function DeclarationIsLexical(Kind: TJsDeclarationKind): Boolean; inline;
{ The declaration kind of an nkVariables node. }
function VariablesKind(Node: TJsNode): TJsDeclarationKind; inline;

implementation

function VariablesKind(Node: TJsNode): TJsDeclarationKind;
begin
  Result := TJsDeclarationKind(Node.Flags and VariablesKindMask);
end;

function DeclarationIsLexical(Kind: TJsDeclarationKind): Boolean;
begin
  Result := Kind in [dkLet, dkConst, dkClass, dkClassInner, dkImport];
end;

{ TJsModuleSyntax }

function TJsModuleSyntax.AddRequest(const Request: TJsModuleRequestEntry): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Requests) do
    if (Requests[Index].Specifier = Request.Specifier) and (Requests[Index].Json = Request.Json) and
      (Requests[Index].Unsupported = Request.Unsupported) then
      Exit(Index);
  Result := Length(Requests);
  SetLength(Requests, Result + 1);
  Requests[Result] := Request;
end;

function TJsModuleSyntax.AddImport(Request: Integer; const ImportName, LocalName: UnicodeString;
  IsNamespace: Boolean; Variable: TJsVariable): Integer;
begin
  Result := Length(Imports);
  SetLength(Imports, Result + 1);
  Imports[Result].Request := Request;
  Imports[Result].ImportName := ImportName;
  Imports[Result].IsNamespace := IsNamespace;
  Imports[Result].LocalName := LocalName;
  Imports[Result].Variable := Variable;
end;

function TJsModuleSyntax.HasExport(const Name: UnicodeString): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(LocalExports) do
    if LocalExports[Index].ExportName = Name then
      Exit(True);
  for Index := 0 to High(IndirectExports) do
    if IndirectExports[Index].ExportName = Name then
      Exit(True);
  Result := False;
end;

procedure TJsModuleSyntax.AddExport(const Entry: TJsExportEntry);
begin
  if Entry.Request < 0 then
  begin
    SetLength(LocalExports, Length(LocalExports) + 1);
    LocalExports[High(LocalExports)] := Entry;
  end
  else
  begin
    SetLength(IndirectExports, Length(IndirectExports) + 1);
    IndirectExports[High(IndirectExports)] := Entry;
  end;
end;

procedure TJsNode.Add(Node: TJsNode);
begin
  if Count >= Length(List) then
    SetLength(List, Length(List) * 2 + 4);
  List[Count] := Node;
  Inc(Count);
end;

procedure TJsNode.ReleaseFields;
begin
  { Most are empty: tested here rather than in a runtime call each. }
  if Pointer(Text) <> nil then
    Text := '';
  if Pointer(Name) <> nil then
    Name := '';
  if Pointer(List) <> nil then
    List := nil;
  if Pointer(DynamicScopes) <> nil then
    DynamicScopes := nil;
end;

function TJsVariable.IsLexical: Boolean;
begin
  Result := DeclarationIsLexical(Kind);
end;

function TJsVariable.BlocksVar: Boolean;
begin
  Result := DeclarationIsLexical(Kind) or
    ((Kind = dkFunction) and not (Scope.Kind in [skScript, skFunction, skEval, skModule]));
end;

function TJsScope.HasEnvironment: Boolean;
begin
  Result := EnvironmentSize > 0;
end;

const
  { Scopes with more variables than this find names through a hash. }
  LinearFindLimit = 12;

function NameHash(const Name: UnicodeString): Cardinal; inline;
begin
  Result := Js.Lexer.NameHash(PWideChar(Name), Length(Name));
end;

{ Adds Variables[Index] unless an earlier variable has its name (Find
  gives the first declaration). }
procedure TJsScope.IndexVariable(Index: Integer);
var
  Mask, Slot: Cardinal;
  Name: UnicodeString;
begin
  Name := Variables[Index].Name;
  Mask := Cardinal(Length(FNameSlots) - 1);
  Slot := NameHash(Name) and Mask;
  while FNameSlots[Slot] <> 0 do
  begin
    if Variables[FNameSlots[Slot] - 1].Name = Name then
      Exit;
    Slot := (Slot + 1) and Mask;
  end;
  FNameSlots[Slot] := Index + 1;
end;

procedure TJsScope.UpdateNameIndex;
var
  Size, Index: Integer;
begin
  if VariableCount * 2 > Length(FNameSlots) then
  begin
    Size := 64;
    while Size < VariableCount * 4 do
      Size := Size * 2;
    FNameSlots := nil;
    SetLength(FNameSlots, Size);
    FIndexedCount := 0;
  end;
  for Index := FIndexedCount to VariableCount - 1 do
    IndexVariable(Index);
  FIndexedCount := VariableCount;
end;

{ The same name: interned names are mostly the same string, and other
  lengths never match (both tested before a comparison call). }
function SameName(const A, B: UnicodeString): Boolean; inline;
begin
  Result := (Pointer(A) = Pointer(B)) or ((Length(A) = Length(B)) and (A = B));
end;

function TJsScope.Find(const Name: UnicodeString): TJsVariable;
var
  Index: Integer;
  Mask, Slot: Cardinal;
begin
  if VariableCount <= LinearFindLimit then
  begin
    for Index := 0 to VariableCount - 1 do
      if SameName(Variables[Index].Name, Name) then
        Exit(Variables[Index]);
    if Backing <> nil then
      Exit(Backing.Restore(Self, Name));
    Exit(nil);
  end;
  if FIndexedCount <> VariableCount then
    UpdateNameIndex;
  Mask := Cardinal(Length(FNameSlots) - 1);
  Slot := NameHash(Name) and Mask;
  while FNameSlots[Slot] <> 0 do
  begin
    Result := Variables[FNameSlots[Slot] - 1];
    if SameName(Result.Name, Name) then
      Exit;
    Slot := (Slot + 1) and Mask;
  end;
  Result := nil;
  if Backing <> nil then
    Result := Backing.Restore(Self, Name);
end;

function TJsScope.DeclareRestored(const Name: UnicodeString; DeclarationKind: TJsDeclarationKind): TJsVariable;
var
  Kept: TObject;
begin
  Kept := Snapshot;
  Result := Declare(Name, DeclarationKind, 0);
  Snapshot := Kept;
end;

function TJsScope.Declare(const Name: UnicodeString; DeclarationKind: TJsDeclarationKind; Start: Integer): TJsVariable;
begin
  Result := TJsVariable.Create;
  Result.Name := Name;
  Result.Kind := DeclarationKind;
  Result.Scope := Self;
  Result.DeclarationStart := Start;
  Result.Index := -1;
  Snapshot := nil;
  if VariableCount >= Length(Variables) then
    SetLength(Variables, Length(Variables) * 2 + 4);
  Variables[VariableCount] := Result;
  Inc(VariableCount);
end;

procedure TJsScope.AddReference(Node: TJsNode);
begin
  if ReferenceCount >= Length(References) then
    SetLength(References, Length(References) * 2 + 8);
  References[ReferenceCount] := Node;
  Inc(ReferenceCount);
  if (Node.Kind = nkCall) and ((Node.Flags and CallFlagDirectEval) <> 0) then
    HasDirectEval := True;
end;

procedure TJsScope.RemoveVariable(Variable: TJsVariable);
var
  Index: Integer;
begin
  for Index := 0 to VariableCount - 1 do
    if Variables[Index] = Variable then
    begin
      Variables[Index] := Variables[VariableCount - 1];
      Dec(VariableCount);
      Variable.Free;
      { The index is rebuilt on the next search. }
      Snapshot := nil;
      FNameSlots := nil;
      FIndexedCount := 0;
      Exit;
    end;
end;

procedure TJsScope.MarkParameterEvals;
var
  Index: Integer;
begin
  if HasDirectEval then
    for Index := 0 to ReferenceCount - 1 do
      if (References[Index].Kind = nkCall) and ((References[Index].Flags and CallFlagDirectEval) <> 0) then
        References[Index].Flags := References[Index].Flags or CallFlagInParameters;
end;

procedure TJsScope.AddChild(Scope: TJsScope);
begin
  if ChildCount >= Length(Children) then
    SetLength(Children, Length(Children) * 2 + 4);
  Children[ChildCount] := Scope;
  Inc(ChildCount);
end;

destructor TJsScope.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to VariableCount - 1 do
    Variables[Index].Free;
  inherited Destroy;
end;

destructor TJsFunctionInfo.Destroy;
begin
  inherited Destroy;
end;

{ A node's slot taken back (TJsSlotRelease). }
procedure ReleaseNode(Slot: Pointer);
begin
  TJsNode(Slot).ReleaseFields;
end;

constructor TJsAstArena.Create;
begin
  inherited Create;
  FNodes := TJsSlotPool.Create(TJsNode.InstanceSize);
  FReferences := TJsSlotPool.Create(TJsNode.InstanceSize);
end;

{ Nodes are not freed one by one (no destructor, no trip through the
  heap): their fields are released and the pools go. }
destructor TJsAstArena.Destroy;
var
  Index: Integer;
begin
  FNodes.ReleaseAll(@ReleaseNode);
  FReferences.ReleaseAll(@ReleaseNode);
  FReferences.Free;
  FNodes.Free;
  for Index := 0 to FObjectCount - 1 do
    FObjects[Index].Free;
  inherited Destroy;
end;

function TJsAstArena.GetNodeCount: Integer;
begin
  Result := FNodes.Count;
end;

{ A node in a zeroed slot. Zero is every field's initial value (nil
  strings, arrays and references), so the class pointer is all that
  TObject.InitInstance would add: TJsNode has no interfaces and no
  fields needing more initialization. }
function PlaceNode(Slot: Pointer; Kind: TJsNodeKind; Line, Column: Integer): TJsNode; inline;
begin
  PPointer(Slot)^ := Pointer(TJsNode);
  Result := TJsNode(Slot);
  Result.Kind := Kind;
  Result.Line := Line;
  Result.Column := Column;
end;

function TJsAstArena.NewNode(Kind: TJsNodeKind; Line, Column: Integer): TJsNode;
begin
  Result := PlaceNode(FNodes.Allocate, Kind, Line, Column);
end;

function TJsAstArena.NewReferenceNode(Kind: TJsNodeKind; Line, Column: Integer): TJsNode;
begin
  Result := PlaceNode(FReferences.Allocate, Kind, Line, Column);
end;

procedure TJsAstArena.ReleaseNodes(Mark: Integer);
begin
  FNodes.Truncate(Mark, @ReleaseNode);
end;

function CompilesLazily(Info: TJsFunctionInfo): Boolean;
begin
  Result := (Info.Kind in [fkNormal, fkArrow, fkMethod, fkGetter, fkSetter]) and not Info.UsesPrivateNames and
    not Info.InParentheses and (Info.SourceFinish - Info.SourceStart >= LazySourceLength) and
    ((Info.Kind = fkArrow) or (Info.ParametersLine > 0));
end;

procedure TJsAstArena.Own(Item: TObject);
begin
  if FObjectCount >= Length(FObjects) then
    SetLength(FObjects, Length(FObjects) * 2 + 64);
  FObjects[FObjectCount] := Item;
  Inc(FObjectCount);
end;

end.
