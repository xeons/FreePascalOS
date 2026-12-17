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
  The bytecode: a register machine.

  An instruction is an opcode word followed by its operand words (all
  LongInt). Operands are registers (indices relative to the frame's
  base: -2 is the callee, -1 the this value, 0.. the parameters, the
  locals and the temporaries), constant indices, immediates, absolute
  jump targets, and inline cache indices. OperandCounts says how many
  words follow each opcode.

  A call takes its callee in register F, the this value in F + 1 and
  the arguments in F + 2...; the callee's frame starts at F + 2, so the
  arguments are already where its parameters live.
}
unit Js.Bytecode;

{$mode objfpc}{$H+}

interface

type
  TJsOpcode = (
    opNop,
    { Loads: dst }
    opLoadUndefined, opLoadNull, opLoadTrue, opLoadFalse, opLoadHole,
    opLoadInteger,        { dst, value }
    opLoadConstant,       { dst, constant }
    opMove,               { dst, src }
    { Variables }
    opGetEnvironment,     { dst, hops, slot }
    opGetEnvironmentChecked, { dst, hops, slot, name constant }
    opSetEnvironment,     { hops, slot, src }
    opSetEnvironmentChecked, { hops, slot, src, name constant: the binding must be initialised }
    opCheckInitialized,   { register, name constant }
    opGetGlobal,          { dst, name constant, cache }
    opTypeofGlobal,       { dst, name constant }
    opSetGlobal,          { src, name constant, cache, strict }
    opDeclareGlobalVar,   { name constant, function value register or -1, flags (GlobalVarDeletable...) }
    opDeclareGlobalLexical, { name constant, is const }
    opCheckGlobalDeclaration, { name constant, kind (GlobalDeclarationLexical...) }
    opInitializeGlobalLexical, { name constant, src }
    opDeleteGlobal,       { dst, name constant }
    opPushScope,          { size }
    opPopScope,
    opCopyScope,          { per iteration copy of the current scope }
    opThrowConstAssign,   { name constant }
    opThrowReference,     { name constant }
    { Functions }
    opClosure,            { dst, function index }
    opLoadHome,           { dst }
    opLoadNewTarget,      { dst }
    opLoadCallee,         { dst }
    { Objects and properties }
    opNewObject,          { dst }
    opNewArray,           { dst, capacity }
    opGetNamed,           { dst, object, name constant, cache }
    opSetNamed,           { object, name constant, src, cache }
    opGetIndex,           { dst, object, key }
    opSetIndex,           { object, key, src }
    opGetLength,          { dst, object, cache }
    opDeleteNamed,        { dst, object, name constant }
    opDeleteIndex,        { dst, object, key }
    opDefineField,        { object, name constant, src, cache: CreateDataProperty }
    opDefineIndex,        { object, key, src }
    opDefineMethod,       { object, key, function, flags (1 enumerable) }
    opDefineGetter,       { object, key, function, flags }
    opDefineSetter,       { object, key, function, flags }
    opSetPrototypeLiteral,{ object, value: __proto__: in a literal }
    opCopyDataProperties, { target, source, excluded keys array register or -1 }
    opArrayPush,          { array, src }
    opArrayHole,          { array }
    opArraySpread,        { array, iterable }
    { The super base (the home object's prototype, or null) is taken
      when the reference is made, before a right-hand side. }
    opGetSuperBase,       { dst, home object }
    opGetSuper,           { dst, receiver, key, super base }
    opSetSuper,           { receiver, key, src, super base }
    opGetPrivate,         { dst, object, private name }
    opSetPrivate,         { object, private name, src }
    opDefinePrivate,      { object, private name, src }
    opDefinePrivateMethod, { object, private name, src: not writable }
    opDefinePrivateAccessor, { object, private name, getter, setter }
    opPrivateIn,          { dst, private name, object }
    opNewPrivateName,     { dst, description constant }
    opMakeClass,          { dst (constructor; dst + 1 gets the prototype), constructor function, heritage or -1 }
    opSetClassFields,     { constructor, initializer function }
    opRunClassFields,     { this value, function: runs the function's field initializer }
    opSetClassSlot,       { initializer function, index, src }
    opGetClassSlot,       { dst, index (of the callee's class slots) }
    opSetHome,            { function, home object }
    opSetFunctionName,    { function, key, prefix (0 none, 1 get, 2 set) }
    { Operators }
    opAdd, opSubtract, opMultiply, opDivide, opModulo, opExponent,
    opBitAnd, opBitOr, opBitXor, opShiftLeft, opShiftRight, opShiftRightUnsigned,
    opEqual, opNotEqual, opStrictEqual, opStrictNotEqual, opLess, opLessEqual,
    opGreater, opGreaterEqual, opInstanceof, opIn,
                          { all: dst, a, b }
    opNegate, opPlus, opBitNot, opNot, opIncrement, opDecrement, opToNumeric,
    opTypeof, opToPropertyKey, opToString, opVoid,
                          { all: dst, src }
    opTemplateAppend,     { dst, src: dst := dst + ToString(src) }
    opGetTemplateObject,  { dst, constant (template site) }
    { Control }
    opJump,               { target }
    opJumpIfTrue,         { src, target }
    opJumpIfFalse,        { src, target }
    opJumpIfNullish,      { src, target }
    opJumpIfNotNullish,   { src, target }
    opJumpIfUndefined,    { src, target }
    opJumpIfNotUndefined, { src, target }
    opJumpIfLessFalse,    { a, b, target: if not (a < b) }
    opJumpIfLessEqualFalse, { a, b, target }
    opJumpIfGreaterFalse, { a, b, target }
    opJumpIfGreaterEqualFalse, { a, b, target }
    opJumpIfStrictEqualFalse, { a, b, target }
    opJumpIfStrictNotEqualFalse, { a, b, target }
    opCall,               { dst, f, argument count }
    opCallMethod,         { dst, f, argument count (same as call, marks a method call for messages) }
    opTailCall,           { dst, f, argument count: a call in tail position of strict code, made in place
                            of the frame when it can be, as a call followed by the return otherwise }
    opCallSpread,         { dst, f, arguments array }
    opNew,                { dst, f, argument count }
    opNewSpread,          { dst, f, arguments array }
    { The super constructor (opGetSuperBase of the active function, taken
      before the arguments) is checked to be a constructor after them. }
    opSuperCall,          { dst, super constructor, new target, first argument, argument count }
    opSuperCallSpread,    { dst, super constructor, new target, arguments array }
    opThrowIfNotHole,     { src: super() called twice }
    opReturn,             { src }
    opReturnUndefined,
    opThrow,              { src }
    opThrowIfNullish,     { src, message kind }
    opThrowIfNotObject,   { src, message kind }
    { Iteration }
    opGetIterator,        { dst (two registers: iterator, next), src, async }
    opIteratorNext,       { dst, iterator (two registers), done target }
    opIteratorClose,      { iterator (two registers) }
    opIteratorCloseQuiet, { iterator, completion: closing on an abrupt completion; a throw's errors win over
                            the closing's (a return's do not) }
    opForInStart,         { dst, object }
    opForInNext,          { dst, iterator, done target }
    opIteratorRest,       { dst, iterator (rest of the iterator as an array) }
    { Generators and async functions }
    opInitialYield,
    opYield,              { dst, src (dst gets the value sent in) }
    opYieldDelegate,      { dst, iterable }
    opAwait,              { dst, src }
    opAsyncGeneratorYield,{ dst, src }
    opResumeKind,         { dst (the kind of the last resumption: 0 next, 1 throw, 2 return) }
    { Exceptions }
    opRethrowCompletion,  { src (a caught completion: rethrow, or carry on a return) }
    opReturnCompletion,   { src }
    { Misc }
    opDebugger,
    opCreateRestFromArguments, { dst, start }
    opGetArgumentsObject, { dst }
    opRegExp,             { dst, body constant, flags constant }
    opEnterWith,          { (not supported: throws) }
    { Modules }
    opGetImport,          { dst, import index, name constant: an import binding's value }
    opImportCall,         { dst, specifier, options (-1: none): import() }
    opImportMeta,         { dst }
    { Dynamic names: with objects and a function's eval var object }
    opLookupDynamic,      { dst, hops, slot, name constant, kind, this register or -1, found target }
    opStoreDynamic,       { hops, slot, name constant, src, kind, done target }
    opDeleteDynamic,      { dst, hops, slot, name constant, kind, done target }
    { A reference resolved once, before its value is read and written
      (assignments, updates): the dynamic object that has the name, left
      in dst; else dst is kept. }
    opResolveDynamic,     { dst, hops, slot, name constant, kind, found target }
    opGetBindingValue,    { dst, object, name constant: an object binding's value }
    opSetBindingValue,    { object, name constant, src }
    opToObject,           { dst, src }
    opDeclareEvalVar,     { hops, slot, name constant, value register or -1 }
    opDirectEval,         { dst, f, argument count, eval chain index }
    opTailDirectEval,     { the same in tail position: a call of another function than eval is a tail call }
    opMapArguments,       { arguments register: links a sloppy function's arguments to its parameters }
    { Explicit resource management: a scope's resource list (Js.Disposal) }
    opDisposeCreate,      { dst: a new list }
    opDisposeAdd,         { list, value, hint (0 sync, 1 async): a using declaration's value }
    opDisposeBegin,       { list }
    opDisposeStep,        { dst, list, done target: dst gets a value to await }
    opDisposeCaught,      { list, completion: an error the disposal goes on from (a return completion: none) }
    opDisposeFinish,      { list: throws the error the disposal ends with }
    { The same as opSetNamed, opSetIndex, opDeleteNamed and opDeleteIndex,
      strict in sloppy code: a class's heritage and computed keys. }
    opSetNamedStrict,
    opSetIndexStrict,
    opDeleteNamedStrict,
    opDeleteIndexStrict,
    opLast);

const
  { opThrowIfNullish's message: the base of a property reference. }
  NullishPropertyBase = 2;
  { opCheckGlobalDeclaration's kinds. }
  GlobalDeclarationLexical = 0;
  GlobalDeclarationVar = 1;
  GlobalDeclarationFunction = 2;
  { opDeclareGlobalVar's flags: an eval's binding (configurable); a
    sloppy block function's var (Annex B), left out when the name is a
    global lexical or cannot be declared. }
  GlobalVarDeletable = 1;
  GlobalVarLegacyFunction = 2;

var
  { Operand words after each opcode. }
  OperandCounts: array[TJsOpcode] of Byte;

function OpcodeName(Opcode: TJsOpcode): string;

{ The units whose work makes or reads compiled code (lexer, parser,
  scopes, compilers, interpreter) note when they were built, in their
  initialization: compiled code kept from another build is never used
  (the code cache's identity, Js.CodeSerialization). }
procedure NoteCodeShapingUnit(const UnitName, BuiltAt: string);
{ Every noted unit with its build time, sorted by unit. }
function CodeShapingUnits: string;

implementation

uses
  TypInfo;

function OperandCount(Opcode: TJsOpcode): Integer;
begin
  case Opcode of
    opNop, opPopScope, opCopyScope, opReturnUndefined, opInitialYield, opDebugger, opEnterWith, opLast:
      Result := 0;
    opLoadUndefined, opLoadNull, opLoadTrue, opLoadFalse, opLoadHole, opPushScope, opThrowConstAssign,
    opThrowReference, opLoadHome, opLoadNewTarget, opLoadCallee, opNewObject, opArrayHole, opJump,
    opReturn, opThrow, opIteratorClose, opResumeKind, opRethrowCompletion,
    opReturnCompletion, opGetArgumentsObject, opThrowIfNotHole, opImportMeta, opMapArguments,
    opDisposeCreate, opDisposeBegin, opDisposeFinish:
      Result := 1;
    opLoadInteger, opLoadConstant, opMove, opCheckInitialized, opTypeofGlobal, opCheckGlobalDeclaration,
    opDeclareGlobalLexical, opInitializeGlobalLexical, opDeleteGlobal, opClosure, opNewArray,
    opSetPrototypeLiteral, opArrayPush, opArraySpread, opNewPrivateName,
    opSetClassFields, opSetHome, opNegate, opPlus, opBitNot, opNot, opIncrement, opDecrement,
    opToNumeric, opTypeof, opToPropertyKey, opToString, opVoid, opTemplateAppend, opGetTemplateObject,
    opJumpIfTrue, opJumpIfFalse, opJumpIfNullish, opJumpIfNotNullish, opJumpIfUndefined,
    opJumpIfNotUndefined, opIteratorCloseQuiet, opThrowIfNullish, opThrowIfNotObject, opForInStart,
    opIteratorRest, opYield, opYieldDelegate, opAwait, opAsyncGeneratorYield,
    opCreateRestFromArguments, opRunClassFields, opGetClassSlot, opToObject, opGetSuperBase, opDisposeCaught:
      Result := 2;
    opGetEnvironment, opSetEnvironment, opGetGlobal, opGetIndex, opSetIndex, opSetIndexStrict, opGetLength,
    opDeleteNamed, opDeleteIndex, opDeleteNamedStrict, opDeleteIndexStrict, opDefineIndex, opCopyDataProperties, opGetPrivate, opSetPrivate,
    opDefinePrivate, opDefinePrivateMethod, opPrivateIn, opMakeClass, opSetFunctionName, opAdd, opSubtract, opMultiply,
    opDivide, opModulo, opExponent, opBitAnd, opBitOr, opBitXor, opShiftLeft, opShiftRight,
    opShiftRightUnsigned, opEqual, opNotEqual, opStrictEqual, opStrictNotEqual, opLess, opLessEqual,
    opGreater, opGreaterEqual, opInstanceof, opIn, opJumpIfLessFalse, opJumpIfLessEqualFalse,
    opJumpIfGreaterFalse, opJumpIfGreaterEqualFalse, opJumpIfStrictEqualFalse,
    opJumpIfStrictNotEqualFalse, opCall, opCallMethod, opTailCall, opCallSpread, opNew, opNewSpread,
    opGetIterator, opIteratorNext, opForInNext, opRegExp, opSetClassSlot, opGetImport, opImportCall,
    opDeclareGlobalVar, opGetBindingValue, opSetBindingValue, opDisposeAdd, opDisposeStep:
      Result := 3;
    opGetEnvironmentChecked, opSetEnvironmentChecked, opSetGlobal, opGetNamed, opSetNamed, opSetNamedStrict,
    opDefineField, opDefineMethod, opDefineGetter, opDefineSetter, opDefinePrivateAccessor,
    opSuperCallSpread, opGetSuper, opSetSuper:
      Result := 4;
    opSuperCall:
      Result := 5;
    opDeclareEvalVar, opDirectEval, opTailDirectEval:
      Result := 4;
    opStoreDynamic, opDeleteDynamic, opResolveDynamic:
      Result := 6;
    opLookupDynamic:
      Result := 7;
  else
    Result := 0;
  end;
end;

procedure FillOperandCounts;
var
  Opcode: TJsOpcode;
begin
  for Opcode := Low(TJsOpcode) to High(TJsOpcode) do
    OperandCounts[Opcode] := OperandCount(Opcode);
end;

function OpcodeName(Opcode: TJsOpcode): string;
begin
  Result := GetEnumName(TypeInfo(TJsOpcode), Ord(Opcode));
  if Copy(Result, 1, 2) = 'op' then
    Delete(Result, 1, 2);
end;

var
  NotedUnits: array of string;

procedure NoteCodeShapingUnit(const UnitName, BuiltAt: string);
var
  Index: Integer;
  Entry: string;
begin
  Entry := UnitName + '@' + BuiltAt;
  SetLength(NotedUnits, Length(NotedUnits) + 1);
  Index := High(NotedUnits);
  while (Index > 0) and (NotedUnits[Index - 1] > Entry) do
  begin
    NotedUnits[Index] := NotedUnits[Index - 1];
    Dec(Index);
  end;
  NotedUnits[Index] := Entry;
end;

function CodeShapingUnits: string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(NotedUnits) do
    Result := Result + NotedUnits[Index] + ';';
end;

initialization
  FillOperandCounts;
  NoteCodeShapingUnit('Js.Bytecode', {$I %DATE%} + ' ' + {$I %TIME%});
end.
