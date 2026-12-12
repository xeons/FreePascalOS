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
  DisposableStack and AsyncDisposableStack over Js.Disposal's resource
  lists, and the dispose methods of the iterator prototypes
  (Iterator.prototype[Symbol.dispose] and
  %AsyncIteratorPrototype%[Symbol.asyncDispose]).

  AsyncDisposableStack.prototype.disposeAsync awaits as an async
  function would: each value a step gives is resolved to a promise
  whose reactions take the next step.
}
unit Js.Builtins.Disposal;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Interpreter;

procedure InstallDisposal(R: TJsInterpreterRealm);

implementation

uses
  Js.Values,
  Js.Heap,
  Js.Symbols,
  Js.Atoms,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Promises,
  Js.Disposal;

type
  TJsDisposableStack = class(TJsObject)
  public
    Resources: TJsDisposableResources;
    IsAsync: Boolean;
    Disposed: Boolean;
    procedure Trace(Tracer: TJsTracer); override;
  end;

const
  StackNames: array[Boolean] of string = ('DisposableStack', 'AsyncDisposableStack');
  StackPrototypes: array[Boolean] of TJsIntrinsic = (inDisposableStackPrototype, inAsyncDisposableStackPrototype);
  StackHints: array[Boolean] of TJsDisposeHint = (dhSync, dhAsync);

procedure TJsDisposableStack.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkCell(Resources);
end;

function NewStack(R: TJsRealm; Prototype: TJsObject; IsAsync: Boolean): TJsDisposableStack;
begin
  Result := TJsDisposableStack(R.NewObjectOfClass(TJsDisposableStack, Prototype, ocObject));
  Result.IsAsync := IsAsync;
  Result.Resources := NewDisposableResources(R);
end;

{ The this value as a stack of the kind (Magic 0 sync, 1 async). }
function ThisStack(R: TJsRealm; const This: TJsValue; IsAsync: Boolean; out Stack: TJsDisposableStack): Boolean;
begin
  Stack := nil;
  if JsIsObject(This) and (JsAsObject(This) is TJsDisposableStack) and
    (TJsDisposableStack(JsAsObject(This)).IsAsync = IsAsync) then
    Stack := TJsDisposableStack(JsAsObject(This));
  Result := Stack <> nil;
end;

function RequireStack(R: TJsRealm; const This: TJsValue; Callee: TJsNativeFunction;
  out Stack: TJsDisposableStack): Boolean;
begin
  Result := ThisStack(R, This, Callee.Magic = 1, Stack);
  if not Result then
    R.ThrowTypeError(StackNames[Callee.Magic = 1] + ' method called on incompatible receiver ' +
      ValueToPascal(R, This));
end;

{ Requires a stack that is not disposed yet (a ReferenceError). }
function RequirePendingStack(R: TJsRealm; const This: TJsValue; Callee: TJsNativeFunction;
  out Stack: TJsDisposableStack): Boolean;
begin
  Result := RequireStack(R, This, Callee, Stack);
  if Result and Stack.Disposed then
  begin
    R.ThrowError(ekReference, StackNames[Stack.IsAsync] + ' already disposed');
    Result := False;
  end;
end;

function StackConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Prototype: TJsObject;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor ' + StackNames[Callee.Magic = 1] + ' requires ''new'''));
  Prototype := PrototypeFromConstructor(R, NewTarget, StackPrototypes[Callee.Magic = 1]);
  if Prototype = nil then
    Exit(JsException);
  Result := JsObjectValue(NewStack(R, Prototype, Callee.Magic = 1));
end;

function StackUse(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Stack: TJsDisposableStack;
begin
  if not RequirePendingStack(R, This, Callee, Stack) then
    Exit(JsException);
  Result := Arg(Args, ArgCount, 0);
  if not AddDisposableResource(R, Stack.Resources, Result, StackHints[Stack.IsAsync]) then
    Exit(JsException);
end;

function StackAdopt(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Stack: TJsDisposableStack;
begin
  if not RequirePendingStack(R, This, Callee, Stack) then
    Exit(JsException);
  if not JsIsCallable(Arg(Args, ArgCount, 1)) then
    Exit(R.ThrowTypeError(ValueToPascal(R, Arg(Args, ArgCount, 1)) + ' is not a function'));
  Result := Arg(Args, ArgCount, 0);
  Stack.Resources.Append(Result, Args^[1], StackHints[Stack.IsAsync], dcAdopt);
end;

function StackDefer(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Stack: TJsDisposableStack;
begin
  if not RequirePendingStack(R, This, Callee, Stack) then
    Exit(JsException);
  if not JsIsCallable(Arg(Args, ArgCount, 0)) then
    Exit(R.ThrowTypeError(ValueToPascal(R, Arg(Args, ArgCount, 0)) + ' is not a function'));
  Stack.Resources.Append(JsUndefined, Args^[0], StackHints[Stack.IsAsync], dcMethod);
  Result := JsUndefined;
end;

function StackMove(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Stack, Moved: TJsDisposableStack;
begin
  if not RequirePendingStack(R, This, Callee, Stack) then
    Exit(JsException);
  Moved := NewStack(R, R.Intrinsics[StackPrototypes[Stack.IsAsync]], Stack.IsAsync);
  Stack.Resources.MoveTo(Moved.Resources);
  Stack.Disposed := True;
  Result := JsObjectValue(Moved);
end;

function StackDisposed(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Stack: TJsDisposableStack;
begin
  if not RequireStack(R, This, Callee, Stack) then
    Exit(JsException);
  Result := JsBoolean(Stack.Disposed);
end;

function StackDispose(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Stack: TJsDisposableStack;
  Ignored: TJsValue;
begin
  if not RequireStack(R, This, Callee, Stack) then
    Exit(JsException);
  if Stack.Disposed then
    Exit(JsUndefined);
  Stack.Disposed := True;
  BeginDisposal(Stack.Resources);
  while DisposeStep(R, Stack.Resources, Ignored) do
    ;
  if R.Runtime.Terminating or not FinishDisposal(R, Stack.Resources) then
    Exit(JsException);
  Result := JsUndefined;
end;

{ Async disposal: the resource list in Data, the promise in Data2. }

procedure ContinueAsyncDisposal(R: TJsRealm; Resources: TJsDisposableResources; Promise: TJsPromise); forward;

{ An awaited value settled (Magic 1: rejected): the next step. }
function AsyncDisposalResume(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Resources: TJsDisposableResources;
begin
  Resources := TJsDisposableResources(JsAsObject(Callee.Data));
  if Callee.Magic = 1 then
    RecordDisposalError(R, Resources, Arg(Args, ArgCount, 0));
  ContinueAsyncDisposal(R, Resources, TJsPromise(JsAsObject(Callee.Data2)));
  Result := JsUndefined;
end;

procedure ContinueAsyncDisposal(R: TJsRealm; Resources: TJsDisposableResources; Promise: TJsPromise);
var
  AwaitValue: TJsValue;
  Awaited: TJsPromise;
  Settled: array[0..1] of TJsNativeFunction;
  Index: Integer;
begin
  while DisposeStep(R, Resources, AwaitValue) do
  begin
    Awaited := PromiseResolveIntrinsic(R, AwaitValue);
    if Awaited = nil then
    begin
      RecordDisposalError(R, Resources, R.Runtime.TakeException);
      Continue;
    end;
    for Index := 0 to 1 do
    begin
      Settled[Index] := NewNativeFunctionWithKey(R, R.Atom(anEmpty), @AsyncDisposalResume, 1, Index);
      Settled[Index].Data := JsObjectValue(Resources);
      Settled[Index].Data2 := JsObjectValue(Promise);
    end;
    PerformPromiseThen(R, Awaited, JsObjectValue(Settled[0]), JsObjectValue(Settled[1]), JsUndefined,
      JsUndefined, JsUndefined);
    Exit;
  end;
  if R.Runtime.Terminating then
    Exit;
  if Resources.HasError then
    RejectPromise(R, Promise, Resources.Error)
  else
    ResolvePromise(R, Promise, JsUndefined);
end;

function StackDisposeAsync(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Stack: TJsDisposableStack;
  Promise: TJsPromise;
  Mark: Integer;
begin
  Promise := NewPromise(R);
  Result := JsObjectValue(Promise);
  if not ThisStack(R, This, True, Stack) then
  begin
    RejectPromise(R, Promise, JsObjectValue(R.NewError(ekType,
      'AsyncDisposableStack method called on incompatible receiver ' + ValueToPascal(R, This))));
    Exit;
  end;
  if Stack.Disposed then
  begin
    ResolvePromise(R, Promise, JsUndefined);
    Exit;
  end;
  Stack.Disposed := True;
  Mark := R.Runtime.PushRoot(Result);
  BeginDisposal(Stack.Resources);
  ContinueAsyncDisposal(R, Stack.Resources, Promise);
  R.Runtime.PopRoots(Mark);
end;

{ Iterator.prototype[Symbol.dispose]: calls return() if there is one. }
function IteratorDispose(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Method: TJsValue;
begin
  Method := GetMethod(R, This, R.Atom(anReturn));
  if Method = JsException then
    Exit(JsException);
  if Method <> JsUndefined then
    if R.Call(Method, This, nil, 0) = JsException then
      Exit(JsException);
  Result := JsUndefined;
end;

function ReturnUndefined(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsUndefined;
end;

{ %AsyncIteratorPrototype%[Symbol.asyncDispose]: a promise of return()'s
  result, fulfilled with undefined. }
function AsyncIteratorDispose(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Promise, Wrapper: TJsPromise;
  Method, Outcome, Resolve, Reject: TJsValue;
  Unwrap: TJsNativeFunction;
  Mark: Integer;
begin
  Promise := NewPromise(R);
  Result := JsObjectValue(Promise);
  Mark := R.Runtime.PushRoot(Result);
  try
    Method := GetMethod(R, This, R.Atom(anReturn));
    if Method = JsException then
    begin
      RejectPromise(R, Promise, R.Runtime.TakeException);
      Exit;
    end;
    if Method = JsUndefined then
    begin
      ResolvePromise(R, Promise, JsUndefined);
      Exit;
    end;
    Outcome := R.Call(Method, This, nil, 0);
    if Outcome = JsException then
    begin
      RejectPromise(R, Promise, R.Runtime.TakeException);
      Exit;
    end;
    Wrapper := PromiseResolveIntrinsic(R, Outcome);
    if Wrapper = nil then
    begin
      RejectPromise(R, Promise, R.Runtime.TakeException);
      Exit;
    end;
    Unwrap := NewNativeFunctionWithKey(R, R.Atom(anEmpty), @ReturnUndefined, 1);
    CreateResolvingFunctions(R, Promise, Resolve, Reject);
    PerformPromiseThen(R, Wrapper, JsObjectValue(Unwrap), JsUndefined, Result, Resolve, Reject);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

procedure InstallStack(R: TJsInterpreterRealm; IsAsync: Boolean);
var
  Prototype: TJsObject;
  Dispose: TJsValue;
  Magic: Integer;
begin
  Magic := Ord(IsAsync);
  Prototype := R.Intrinsics[StackPrototypes[IsAsync]];
  TJsNativeFunction(DefineConstructor(R, R.GlobalObject, StackNames[IsAsync], @StackConstructor, 0,
    Prototype)).Magic := Magic;
  DefineMethod(R, Prototype, 'adopt', @StackAdopt, 2, Magic);
  DefineMethod(R, Prototype, 'defer', @StackDefer, 1, Magic);
  DefineMethod(R, Prototype, 'move', @StackMove, 0, Magic);
  DefineMethod(R, Prototype, 'use', @StackUse, 1, Magic);
  DefineGetter(R, Prototype, 'disposed', @StackDisposed, Magic);
  if IsAsync then
  begin
    DefineMethod(R, Prototype, 'disposeAsync', @StackDisposeAsync, 0, Magic);
    Dispose := Prototype.GetValue(R, R.Intern('disposeAsync'));
    Prototype.DefineData(R, R.Runtime.SymbolValue(wsAsyncDispose), Dispose, PropertyHidden);
  end
  else
  begin
    DefineMethod(R, Prototype, 'dispose', @StackDispose, 0, Magic);
    Dispose := Prototype.GetValue(R, R.Intern('dispose'));
    Prototype.DefineData(R, R.Runtime.SymbolValue(wsDispose), Dispose, PropertyHidden);
  end;
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString(StackNames[IsAsync]),
    PropertyConfigurable);
end;

procedure InstallDisposal(R: TJsInterpreterRealm);
begin
  InstallStack(R, False);
  InstallStack(R, True);
  DefineSymbolMethod(R, R.Intrinsics[inIteratorPrototype], wsDispose, '[Symbol.dispose]', @IteratorDispose, 0);
  DefineSymbolMethod(R, R.Intrinsics[inAsyncIteratorPrototype], wsAsyncDispose, '[Symbol.asyncDispose]',
    @AsyncIteratorDispose, 0);
end;

end.
