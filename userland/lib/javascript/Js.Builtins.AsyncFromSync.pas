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
  CreateAsyncFromSyncIterator (ECMA-262 27.1.6): a sync iterator seen
  through the async iterator protocol, for for-await and an async
  generator's yield* over a sync iterable. next, return and throw call
  the sync iterator and answer with a promise of its result, whose value
  is awaited first; a rejected value closes the iterator (but for
  return, and a result already done).
}
unit Js.Builtins.AsyncFromSync;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Values,
  Js.Heap,
  Js.Atoms,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Promises;

type
  TJsAsyncFromSyncIterator = class(TJsObject)
  public
    Sync: TJsIteratorRecord;
    procedure Trace(Tracer: TJsTracer); override;
  end;

{ The async iterator record over Sync. }
procedure CreateAsyncFromSyncIterator(R: TJsRealm; const Sync: TJsIteratorRecord; out Iterator: TJsIteratorRecord);
procedure InstallAsyncFromSync(R: TJsRealm);

implementation

const
  MethodNext = 0;
  MethodReturn = 1;
  MethodThrow = 2;

procedure TJsAsyncFromSyncIterator.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkValue(Sync.Iterator);
  Tracer.MarkValue(Sync.NextMethod);
end;

procedure CreateAsyncFromSyncIterator(R: TJsRealm; const Sync: TJsIteratorRecord; out Iterator: TJsIteratorRecord);
var
  Made: TJsAsyncFromSyncIterator;
  Prototype: TJsObject;
begin
  Prototype := R.Intrinsics[inAsyncFromSyncIteratorPrototype];
  Made := TJsAsyncFromSyncIterator(R.NewObjectOfClass(TJsAsyncFromSyncIterator, Prototype, ocIterator));
  Made.Sync := Sync;
  Iterator.Iterator := JsObjectValue(Made);
  Iterator.NextMethod := Prototype.GetValue(R, R.Atom(anNext));
  Iterator.Done := False;
end;

{ The pending exception rejects Promise. }
function RejectWithException(R: TJsRealm; Promise: TJsPromise): TJsValue;
begin
  Result := JsObjectValue(Promise);
  if R.Runtime.Terminating then
    Exit(JsException);
  RejectPromise(R, Promise, R.Runtime.TakeException);
end;

{ The settled value, as an iterator result (Magic: done). }
function UnwrapValue(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := CreateIterResult(R, Arg(Args, ArgCount, 0), Callee.Magic <> 0);
end;

{ A rejected value: the sync iterator (Data) is closed, the rejection
  goes on. }
function CloseOnRejection(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  IteratorClose(R, Callee.Data, True);
  if R.Runtime.Terminating then
    Exit(JsException);
  R.Throw(Arg(Args, ArgCount, 0));
  Result := JsException;
end;

{ AsyncFromSyncIteratorContinuation: Promise settles with Outcome
  (an iterator result object), its value awaited. }
function Continuation(R: TJsRealm; Iterator: TJsAsyncFromSyncIterator; Outcome: TJsValue; Promise: TJsPromise;
  CloseOnReject: Boolean): TJsValue;
var
  DoneValue, Value: TJsValue;
  Done: Boolean;
  Wrapper: TJsPromise;
  OnFulfilled, OnRejected, Resolve, Reject: TJsValue;
  Closer: TJsNativeFunction;
begin
  DoneValue := JsAsObject(Outcome).GetValue(R, R.Atom(anDone));
  if DoneValue = JsException then
    Exit(RejectWithException(R, Promise));
  Done := ToBoolean(DoneValue);
  Value := JsAsObject(Outcome).GetValue(R, R.Atom(anValue));
  if Value = JsException then
    Exit(RejectWithException(R, Promise));
  Wrapper := PromiseResolveIntrinsic(R, Value);
  if Wrapper = nil then
  begin
    if not Done and CloseOnReject then
      IteratorClose(R, Iterator.Sync.Iterator, True);
    Exit(RejectWithException(R, Promise));
  end;
  OnFulfilled := JsObjectValue(NewNativeFunctionWithKey(R, R.Atom(anEmpty), @UnwrapValue, 1, Ord(Done)));
  OnRejected := JsUndefined;
  if not Done and CloseOnReject then
  begin
    Closer := NewNativeFunctionWithKey(R, R.Atom(anEmpty), @CloseOnRejection, 1);
    Closer.Data := Iterator.Sync.Iterator;
    OnRejected := JsObjectValue(Closer);
  end;
  CreateResolvingFunctions(R, Promise, Resolve, Reject);
  PerformPromiseThen(R, Wrapper, OnFulfilled, OnRejected, JsObjectValue(Promise), Resolve, Reject);
  Result := JsObjectValue(Promise);
end;

{ %AsyncFromSyncIteratorPrototype%.next, return and throw (Magic). }
function AsyncFromSyncMethod(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Iterator: TJsAsyncFromSyncIterator;
  Promise: TJsPromise;
  Method, Outcome: TJsValue;
  Mark: Integer;
begin
  Promise := NewPromise(R);
  Result := JsObjectValue(Promise);
  if not JsIsObject(This) or not (JsAsObject(This) is TJsAsyncFromSyncIterator) then
  begin
    R.ThrowTypeError('Not an async-from-sync iterator');
    Exit(RejectWithException(R, Promise));
  end;
  Iterator := TJsAsyncFromSyncIterator(JsAsObject(This));
  Mark := R.Runtime.PushRoot(Result);
  try
    if Callee.Magic = MethodNext then
      Method := Iterator.Sync.NextMethod
    else
    begin
      if Callee.Magic = MethodReturn then
        Method := GetMethod(R, Iterator.Sync.Iterator, R.Atom(anReturn))
      else
        Method := GetMethod(R, Iterator.Sync.Iterator, R.Atom(anThrow));
      if Method = JsException then
        Exit(RejectWithException(R, Promise));
      if Method = JsUndefined then
      begin
        if Callee.Magic = MethodReturn then
        begin
          ResolvePromise(R, Promise, CreateIterResult(R, Arg(Args, ArgCount, 0), True));
          Exit;
        end;
        { No throw: the iterator is closed, and that is an error. }
        if IteratorClose(R, Iterator.Sync.Iterator, False) then
          R.ThrowTypeError('The iterator does not provide a ''throw'' method');
        Exit(RejectWithException(R, Promise));
      end;
    end;
    { next() and return() pass on a value only when given one. }
    if (ArgCount > 0) or (Callee.Magic = MethodThrow) then
      Outcome := R.Call(Method, Iterator.Sync.Iterator, PJsValue(@Args^[0]), 1)
    else
      Outcome := R.Call(Method, Iterator.Sync.Iterator, nil, 0);
    if Outcome = JsException then
      Exit(RejectWithException(R, Promise));
    if not JsIsObject(Outcome) then
    begin
      R.ThrowTypeError('Iterator result ' + ValueToPascal(R, Outcome) + ' is not an object');
      Exit(RejectWithException(R, Promise));
    end;
    Result := Continuation(R, Iterator, Outcome, Promise, Callee.Magic <> MethodReturn);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

procedure InstallAsyncFromSync(R: TJsRealm);
var
  Prototype: TJsObject;
begin
  Prototype := R.Intrinsics[inAsyncFromSyncIteratorPrototype];
  DefineMethod(R, Prototype, 'next', @AsyncFromSyncMethod, 1, MethodNext);
  DefineMethod(R, Prototype, 'return', @AsyncFromSyncMethod, 1, MethodReturn);
  DefineMethod(R, Prototype, 'throw', @AsyncFromSyncMethod, 1, MethodThrow);
end;

end.
