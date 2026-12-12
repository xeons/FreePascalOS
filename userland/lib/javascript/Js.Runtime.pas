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
  The runtime: what all realms of one engine share.

  The heap, the atom table, the root shape, the well-known symbols, the
  one-character strings, the exception being thrown, the interrupt
  request and the temporary roots of native code.

  An exception travels as JsException returned up the calls, the value
  thrown waiting here (Exception). Termination - an interrupt, the
  memory limit - is an exception that no catch or finally stops
  (Terminating).

  Temporary roots: native code that holds a value in a Pascal variable
  across anything that may run JavaScript pushes it here
  (Mark := PushRoot(V); ... PopRoots(Mark)) so a collection keeps it.

  EJsError carries an uncaught JavaScript exception out to Pascal (the
  embedding API raises it). A Pascal exception that reaches the
  interpreter loop from a built-in becomes a JavaScript error thrown at
  the faulting instruction (Js.Interpreter); PascalExceptionReporter,
  when set, is told of it first, inside the handler, so an embedder can
  log the back trace (ExceptAddr, ExceptFrames).
}
unit Js.Runtime;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Symbols,
  Js.Atoms,
  Js.Shapes;

type
  { An uncaught JavaScript exception (or a syntax error), as text. }
  EJsError = class(Exception)
  public
    { "TypeError", "SyntaxError"... ('' when a non-error was thrown). }
    ErrorName: string;
    { The stack trace (or the message). }
    StackText: string;
    { What was thrown (HasThrown false for a syntax error); not rooted:
      report it before running script again. }
    HasThrown: Boolean;
    Thrown: TJsValue;
    { The exception was an uncatchable termination (an interrupt, the
      memory limit). }
    WasTerminating: Boolean;
  end;

  TJsPascalExceptionReporter = procedure(Fault: Exception);

  TJsRuntime = class
  private
    FTempRoots: TJsValueList;
    FTempRootCount: Integer;
    FCharacterStrings: array[0..255] of TJsString;
    procedure MarkRoots(Tracer: TJsTracer);
  public
    Heap: TJsHeap;
    Atoms: TJsAtomTable;
    RootShape: TJsShape;
    WellKnownSymbols: array[TJsWellKnownSymbol] of TJsSymbol;
    { The global symbol registry (Symbol.for), shared by every realm of
      the runtime: a cell made by the first realm (Js.Builtins.Symbol). }
    SymbolRegistry: TJsCell;
    { The promises of Atomics.waitAsync waiting for a notify (made by
      the first waitAsync that waits, Js.Builtins.Atomics). }
    AtomicsWaiters: TJsCell;
    EmptyString: TJsString;
    { The value being thrown, while HasException. }
    Exception: TJsValue;
    HasException: Boolean;
    { The exception is an uncatchable termination. }
    Terminating: Boolean;
    { Set by any thread to stop the running script at its next check. }
    InterruptRequested: LongBool;
    { Bumped when a prototype gains an accessor or read-only property or
      an object's prototype changes: caches of property additions that
      assumed no setter on the chain compare it. }
    PrototypeEpoch: LongWord;
    { Bumped when an object marked as a prototype gains, loses or
      changes a named property, or an object's prototype changes:
      caches of properties found deeper on a prototype chain compare it. }
    PrototypeShapeEpoch: LongWord;
    { Above zero while an object makes a lazy member (Js.LazyMembers):
      its properties then leave the prototype epochs alone. }
    MakingLazyMembers: Integer;
    { The compiled regular expressions kept for reuse (a
      TRxProgramCache of Js.Builtins.RegExp; freed with the runtime). }
    RegExpPrograms: TObject;
    { The built-ins compiled once for every realm (a TJsSharedScripts of
      Js.SharedScripts; freed with the runtime, before its heap). }
    SharedScripts: TObject;
    { The interpreter's idle register stacks (a TJsStackPool of
      Js.Interpreter; freed with the runtime). }
    StackPool: TObject;
    constructor Create;
    destructor Destroy; override;
    function PushRoot(Value: TJsValue): Integer;
    procedure PopRoots(Mark: Integer); inline;
    { The mark PushRoot would return now. }
    function RootMark: Integer; inline;
    { Replaces a pushed root's value. }
    procedure SetRoot(Index: Integer; Value: TJsValue); inline;
    function CharacterString(Code: Word): TJsString;
    function Intern(const Text: string): TJsValue;
    function AtomValue(Name: TJsAtomName): TJsValue; inline;
    function SymbolValue(Symbol: TJsWellKnownSymbol): TJsValue; inline;
    function NewString(const Text: string): TJsValue;
    function NewStringValue(Text: TJsString): TJsValue; inline;
    { Takes the pending exception. }
    function TakeException: TJsValue;
  end;

var
  PascalExceptionReporter: TJsPascalExceptionReporter = nil;

function JsAsString(Value: TJsValue): TJsString; inline;
function JsStringValue(Text: TJsString): TJsValue; inline;

implementation

function JsAsString(Value: TJsValue): TJsString;
begin
  Result := TJsString(Pointer(PtrUInt(Value and JsPayloadMask)));
end;

function JsStringValue(Text: TJsString): TJsValue;
begin
  Result := JsStringBase or QWord(PtrUInt(Text));
end;

constructor TJsRuntime.Create;
var
  Symbol: TJsWellKnownSymbol;
begin
  inherited Create;
  Heap := TJsHeap.Create;
  Atoms := TJsAtomTable.Create(Heap);
  RootShape := NewRootShape(Heap);
  EmptyString := Atoms.Name(anEmpty);
  for Symbol := Low(TJsWellKnownSymbol) to High(TJsWellKnownSymbol) do
    WellKnownSymbols[Symbol] := NewSymbol(Heap, Atoms.InternUtf8('Symbol.' + WellKnownSymbolNames[Symbol]));
  Heap.AddRootProvider(@MarkRoots);
  Exception := JsUndefined;
end;

destructor TJsRuntime.Destroy;
begin
  SharedScripts.Free;
  StackPool.Free;
  StackPool := nil;
  Atoms.Free;
  Heap.Free;
  RegExpPrograms.Free;
  inherited Destroy;
end;

procedure TJsRuntime.MarkRoots(Tracer: TJsTracer);
var
  Symbol: TJsWellKnownSymbol;
  Index: Integer;
begin
  Tracer.MarkCell(RootShape);
  for Symbol := Low(TJsWellKnownSymbol) to High(TJsWellKnownSymbol) do
    Tracer.MarkCell(WellKnownSymbols[Symbol]);
  if SymbolRegistry <> nil then
    Tracer.MarkCell(SymbolRegistry);
  if AtomicsWaiters <> nil then
    Tracer.MarkCell(AtomicsWaiters);
  for Index := 0 to 255 do
    if FCharacterStrings[Index] <> nil then
      Tracer.MarkCell(FCharacterStrings[Index]);
  Tracer.MarkValue(Exception);
  if FTempRootCount > 0 then
    Tracer.MarkValues(@FTempRoots[0], FTempRootCount);
end;

function TJsRuntime.PushRoot(Value: TJsValue): Integer;
begin
  Result := FTempRootCount;
  if FTempRootCount >= Length(FTempRoots) then
    SetLength(FTempRoots, Length(FTempRoots) * 2 + 64);
  FTempRoots[FTempRootCount] := Value;
  Inc(FTempRootCount);
end;

procedure TJsRuntime.PopRoots(Mark: Integer);
begin
  FTempRootCount := Mark;
end;

function TJsRuntime.RootMark: Integer;
begin
  Result := FTempRootCount;
end;

procedure TJsRuntime.SetRoot(Index: Integer; Value: TJsValue);
begin
  FTempRoots[Index] := Value;
end;

function TJsRuntime.CharacterString(Code: Word): TJsString;
var
  Unit16: Word;
begin
  if Code < 256 then
  begin
    if FCharacterStrings[Code] = nil then
    begin
      Unit16 := Code;
      FCharacterStrings[Code] := Atoms.Intern(NewUtf16String(Heap, @Unit16, 1));
    end;
    Exit(FCharacterStrings[Code]);
  end;
  Unit16 := Code;
  Result := NewUtf16String(Heap, @Unit16, 1);
end;

function TJsRuntime.Intern(const Text: string): TJsValue;
begin
  Result := JsStringValue(Atoms.InternUtf8(Text));
end;

function TJsRuntime.AtomValue(Name: TJsAtomName): TJsValue;
begin
  Result := JsStringValue(Atoms.Name(Name));
end;

function TJsRuntime.SymbolValue(Symbol: TJsWellKnownSymbol): TJsValue;
begin
  Result := JsSymbolValue(WellKnownSymbols[Symbol]);
end;

function TJsRuntime.NewString(const Text: string): TJsValue;
begin
  Result := JsStringValue(NewStringFromUtf8(Heap, Text));
end;

function TJsRuntime.NewStringValue(Text: TJsString): TJsValue;
begin
  Result := JsStringValue(Text);
end;

function TJsRuntime.TakeException: TJsValue;
begin
  Result := Exception;
  Exception := JsUndefined;
  HasException := False;
end;

end.
