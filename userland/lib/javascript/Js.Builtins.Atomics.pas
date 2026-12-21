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
  Atomics, for one agent: the read-modify-write operations on integer
  typed arrays are plain loads and stores (nothing else runs at the
  same time), wait cannot block (the agent is a main thread, as in a
  browser window: a TypeError), and pause returns at once.
  waitAsync's promises wait in the runtime's waiter list (one for the
  agent, keyed by the address of the element) until a notify of the
  same element settles them with "ok", or a finite timeout's timer (one
  of the realm's, which the host's event loop runs: TJsRealm.AddTimer)
  with "timed-out".
}
unit Js.Builtins.Atomics;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Interpreter;

procedure InstallAtomics(R: TJsInterpreterRealm);

implementation

uses
  Js.Values,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.BigIntegers,
  Js.ArrayBuffers,
  Js.Promises;

const
  OperationAdd = 0;
  OperationAnd = 1;
  OperationExchange = 2;
  OperationOr = 3;
  OperationSub = 4;
  OperationXor = 5;
  OperationLoad = 6;
  OperationStore = 7;
  OperationCompareExchange = 8;

{ ValidateIntegerTypedArray: Waitable takes Int32Array and
  BigInt64Array only. }
function ValidateIntegerTypedArray(R: TJsRealm; Value: TJsValue; Waitable: Boolean;
  out Target: TJsTypedArray): Boolean;
begin
  Result := False;
  Target := nil;
  if not JsIsObject(Value) or not (JsAsObject(Value) is TJsTypedArray) then
  begin
    R.ThrowTypeError('Argument is not a typed array');
    Exit;
  end;
  Target := TJsTypedArray(JsAsObject(Value));
  if Target.IsOutOfBounds then
  begin
    R.ThrowTypeError('Typed array is detached or out of bounds');
    Exit;
  end;
  if Waitable then
  begin
    if not (Target.ElementKind in [taInt32, taBigInt64]) then
    begin
      R.ThrowTypeError('Atomics.wait works on Int32Array and BigInt64Array only');
      Exit;
    end;
  end
  else if Target.ElementKind in [taUint8Clamped, taFloat16, taFloat32, taFloat64] then
  begin
    R.ThrowTypeError('Atomics operations work on integer typed arrays only');
    Exit;
  end;
  Result := True;
end;

{ ValidateAtomicAccess: the index against the length the array had
  before the index was converted. }
function ValidateAtomicAccess(R: TJsRealm; Target: TJsTypedArray; IndexValue: TJsValue; out Index: SizeInt): Boolean;
var
  Length: SizeInt;
  Requested: Int64;
begin
  Result := False;
  Index := 0;
  Length := Target.CurrentLength;
  if not ToIndex(R, IndexValue, Requested) then
    Exit;
  if Requested >= Length then
  begin
    R.ThrowRangeError('Invalid atomic access index');
    Exit;
  end;
  Index := Requested;
  Result := True;
end;

function AtomicTarget(R: TJsRealm; Value, IndexValue: TJsValue; WaitableOnly: Boolean; out Target: TJsTypedArray;
  out Index: SizeInt): Boolean;
begin
  Index := 0;
  Result := ValidateIntegerTypedArray(R, Value, WaitableOnly, Target) and
    ValidateAtomicAccess(R, Target, IndexValue, Index);
end;

{ RevalidateAtomicAccess: a conversion may have detached or shrunk the
  buffer. }
function RevalidateAtomicAccess(R: TJsRealm; Target: TJsTypedArray; Index: SizeInt): Boolean;
begin
  Result := not Target.IsOutOfBounds and (Index < Target.CurrentLength);
  if not Result then
    R.ThrowTypeError('Typed array is detached or out of bounds');
end;

{ The operand as the integer bits stored (low 64 bits). }
function OperandBits(R: TJsRealm; Kind: TJsTypedArrayKind; Value: TJsValue): QWord;
begin
  if IsBigIntKind(Kind) then
    Result := QWord(BigIntToInt64(TJsBigInt(JsAsCell(Value))))
  else
    Result := QWord(Int64(DoubleToInt32(JsNumberValue(Value)))) and QWord($FFFFFFFF);
end;

function ReadBits(Target: TJsTypedArray; Index: SizeInt): QWord;
var
  Address: PByte;
begin
  Address := Target.ElementAddress(Index);
  case Target.ElementSize of
    1: Result := Address^;
    2: Result := PWord(Address)^;
    4: Result := PLongWord(Address)^;
  else
    Result := PQWord(Address)^;
  end;
end;

procedure WriteBits(Target: TJsTypedArray; Index: SizeInt; Bits: QWord);
var
  Address: PByte;
begin
  Address := Target.ElementAddress(Index);
  case Target.ElementSize of
    1: Address^ := Byte(Bits);
    2: PWord(Address)^ := Word(Bits);
    4: PLongWord(Address)^ := LongWord(Bits);
  else
    PQWord(Address)^ := Bits;
  end;
end;

function AtomicsOperation(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Target: TJsTypedArray;
  Index: SizeInt;
  Value, Replacement: TJsValue;
  Old, Operand, Bits, Expected: QWord;
  Mask: QWord;
begin
  if not AtomicTarget(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1), False, Target, Index) then
    Exit(JsException);
  if Callee.Magic = OperationLoad then
  begin
    if not RevalidateAtomicAccess(R, Target, Index) then
      Exit(JsException);
    Exit(TypedArrayGet(R, Target, Index));
  end;
  Value := ConvertForKind(R, Target.ElementKind, Arg(Args, ArgCount, 2));
  if Value = JsException then
    Exit(JsException);
  Replacement := JsUndefined;
  if Callee.Magic = OperationCompareExchange then
  begin
    Replacement := ConvertForKind(R, Target.ElementKind, Arg(Args, ArgCount, 3));
    if Replacement = JsException then
      Exit(JsException);
  end;
  if not RevalidateAtomicAccess(R, Target, Index) then
    Exit(JsException);
  if Callee.Magic = OperationStore then
  begin
    WriteElement(R, Target.ElementKind, Target.ElementAddress(Index), Value);
    if IsBigIntKind(Target.ElementKind) then
      Exit(Value);
    { The value stored is ToIntegerOrInfinity of the number. }
    if IsNaNDouble(JsNumberValue(Value)) then
      Exit(JsInteger(0));
    if IsFiniteDouble(JsNumberValue(Value)) then
      Exit(JsNumber(Int(JsNumberValue(Value)) + 0));
    Exit(Value);
  end;
  Result := TypedArrayGet(R, Target, Index);
  Old := ReadBits(Target, Index);
  Operand := OperandBits(R, Target.ElementKind, Value);
  if Target.ElementSize = 8 then
    Mask := QWord($FFFFFFFFFFFFFFFF)
  else
    Mask := (QWord(1) shl (Target.ElementSize * 8)) - 1;
  case Callee.Magic of
    OperationAdd: Bits := Old + Operand;
    OperationAnd: Bits := Old and Operand;
    OperationExchange: Bits := Operand;
    OperationOr: Bits := Old or Operand;
    OperationSub: Bits := Old - Operand;
    OperationXor: Bits := Old xor Operand;
  else
    begin
      Expected := Operand and Mask;
      if (Old and Mask) <> Expected then
        Exit;
      Bits := OperandBits(R, Target.ElementKind, Replacement);
    end;
  end;
  WriteBits(Target, Index, Bits and Mask);
end;

function AtomicsIsLockFree(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Size: Double;
begin
  if not ToIntegerOrInfinity(R, Arg(Args, ArgCount, 0), Size) then
    Exit(JsException);
  Result := JsBoolean((Size = 1) or (Size = 2) or (Size = 4) or (Size = 8));
end;

type
  { The promises of Atomics.waitAsync waiting, in the order they began
    (notify wakes the earliest first). }
  TJsAtomicsWaiter = record
    Address: PByte;
    Promise: TJsPromise;
    { The timeout's timer (0: none) and the realm that has it. }
    TimerId: Integer;
    TimerRealm: TJsRealm;
  end;

  TJsAtomicsWaiterList = class(TJsCell)
  public
    Waiters: array of TJsAtomicsWaiter;
    Count: Integer;
    procedure Trace(Tracer: TJsTracer); override;
  end;

procedure TJsAtomicsWaiterList.Trace(Tracer: TJsTracer);
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    Tracer.MarkCell(Waiters[Index].Promise);
end;

function WaiterList(R: TJsRealm): TJsAtomicsWaiterList;
begin
  if R.Runtime.AtomicsWaiters = nil then
  begin
    Result := TJsAtomicsWaiterList.Create;
    R.Heap.Register(Result, ckOther);
    R.Runtime.AtomicsWaiters := Result;
  end;
  Result := TJsAtomicsWaiterList(R.Runtime.AtomicsWaiters);
end;

{ A waiter's timeout: the promise settles with "timed-out" unless a
  notify took it first. }
procedure WaitTimedOut(R: TJsRealm; const Values: array of TJsValue);
var
  List: TJsAtomicsWaiterList;
  Index: Integer;
  Promise: TJsPromise;
begin
  if R.Runtime.AtomicsWaiters = nil then
    Exit;
  List := WaiterList(R);
  Promise := TJsPromise(JsAsObject(Values[0]));
  for Index := 0 to List.Count - 1 do
    if List.Waiters[Index].Promise = Promise then
    begin
      if Index < List.Count - 1 then
        Move(List.Waiters[Index + 1], List.Waiters[Index], (List.Count - 1 - Index) * SizeOf(TJsAtomicsWaiter));
      Dec(List.Count);
      ResolvePromise(R, Promise, R.NewString('timed-out'));
      Exit;
    end;
end;

(* The { async, value } object waitAsync gives. *)
function WaitResult(R: TJsRealm; Async: Boolean; Value: TJsValue): TJsValue;
var
  Made: TJsObject;
begin
  Made := R.NewObject(R.Intrinsics[inObjectPrototype]);
  Made.CreateDataProperty(R, R.Intern('async'), JsBoolean(Async));
  Made.CreateDataProperty(R, R.Intern('value'), Value);
  Result := JsObjectValue(Made);
end;

{ DoWait: Atomics.wait (Magic 0) and Atomics.waitAsync (Magic 1). }
function AtomicsWait(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Target: TJsTypedArray;
  Index: SizeInt;
  Value: TJsValue;
  Timeout: Double;
  Promise: TJsPromise;
  List: TJsAtomicsWaiterList;
  Mask: QWord;
  Mark: Integer;
begin
  if not ValidateIntegerTypedArray(R, Arg(Args, ArgCount, 0), True, Target) then
    Exit(JsException);
  if not Target.Buffer.Shared then
    Exit(R.ThrowTypeError('Atomics.wait needs a shared typed array'));
  if not ValidateAtomicAccess(R, Target, Arg(Args, ArgCount, 1), Index) then
    Exit(JsException);
  Value := ConvertForKind(R, Target.ElementKind, Arg(Args, ArgCount, 2));
  if Value = JsException then
    Exit(JsException);
  if not ToDouble(R, Arg(Args, ArgCount, 3), Timeout) then
    Exit(JsException);
  if Callee.Magic = 0 then
    Exit(R.ThrowTypeError('Atomics.wait cannot be called in this context'));
  if Target.ElementSize = 8 then
    Mask := QWord($FFFFFFFFFFFFFFFF)
  else
    Mask := QWord($FFFFFFFF);
  if (ReadBits(Target, Index) and Mask) <> (OperandBits(R, Target.ElementKind, Value) and Mask) then
    Exit(WaitResult(R, False, R.NewString('not-equal')));
  if not IsNaNDouble(Timeout) and (Timeout <= 0) then
    Exit(WaitResult(R, False, R.NewString('timed-out')));
  Promise := NewPromise(R);
  Mark := R.Runtime.PushRoot(JsObjectValue(Promise));
  List := WaiterList(R);
  R.Runtime.PopRoots(Mark);
  if List.Count = Length(List.Waiters) then
    SetLength(List.Waiters, List.Count * 2 + 4);
  List.Waiters[List.Count].Address := Target.ElementAddress(Index);
  List.Waiters[List.Count].Promise := Promise;
  List.Waiters[List.Count].TimerId := 0;
  List.Waiters[List.Count].TimerRealm := nil;
  { A finite timeout: a timer of the realm's (the host runs them). }
  if not IsNaNDouble(Timeout) and IsFiniteDouble(Timeout) then
  begin
    List.Waiters[List.Count].TimerId := R.AddTimer(Timeout, @WaitTimedOut, JsObjectValue(Promise),
      JsUndefined, JsUndefined, JsUndefined);
    List.Waiters[List.Count].TimerRealm := R;
  end;
  Inc(List.Count);
  Result := WaitResult(R, True, JsObjectValue(Promise));
end;

function AtomicsNotify(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Target: TJsTypedArray;
  Index: SizeInt;
  Count: Double;
  Address: PByte;
  List: TJsAtomicsWaiterList;
  Woken: array of TJsPromise;
  WokenCount, Reading, Kept, Mark: Integer;
begin
  { Count: every waiter unless given. }
  if not AtomicTarget(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1), True, Target, Index) then
    Exit(JsException);
  Count := 1.7e308;
  if Arg(Args, ArgCount, 2) <> JsUndefined then
  begin
    if not ToIntegerOrInfinity(R, Args^[2], Count) then
      Exit(JsException);
    if Count < 0 then
      Count := 0;
  end;
  if not Target.Buffer.Shared or (R.Runtime.AtomicsWaiters = nil) then
    Exit(JsInteger(0));
  { The buffer is shared: it cannot be detached, and the index stays in
    bounds as a shared buffer only grows. }
  Address := Target.ElementAddress(Index);
  List := WaiterList(R);
  Woken := nil;
  WokenCount := 0;
  Kept := 0;
  for Reading := 0 to List.Count - 1 do
    if (List.Waiters[Reading].Address = Address) and (WokenCount < Count) then
    begin
      SetLength(Woken, WokenCount + 1);
      Woken[WokenCount] := List.Waiters[Reading].Promise;
      if List.Waiters[Reading].TimerId <> 0 then
        List.Waiters[Reading].TimerRealm.CancelTimer(List.Waiters[Reading].TimerId);
      Inc(WokenCount);
    end
    else
    begin
      List.Waiters[Kept] := List.Waiters[Reading];
      Inc(Kept);
    end;
  List.Count := Kept;
  Mark := R.Runtime.RootMark;
  for Reading := 0 to WokenCount - 1 do
    R.Runtime.PushRoot(JsObjectValue(Woken[Reading]));
  for Reading := 0 to WokenCount - 1 do
    ResolvePromise(R, Woken[Reading], R.NewString('ok'));
  R.Runtime.PopRoots(Mark);
  Result := JsInteger(WokenCount);
end;

function AtomicsPause(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Hint: TJsValue;
begin
  Hint := Arg(Args, ArgCount, 0);
  if (Hint <> JsUndefined) and not (JsIsInteger(Hint) or (JsIsDouble(Hint) and
    (Int(JsAsDouble(Hint)) = JsAsDouble(Hint)))) then
    Exit(R.ThrowTypeError('Atomics.pause expects an integer'));
  Result := JsUndefined;
end;

procedure InstallAtomics(R: TJsInterpreterRealm);
var
  Atomics: TJsObject;
begin
  Atomics := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.GlobalObject.DefineData(R, R.Intern('Atomics'), JsObjectValue(Atomics), PropertyHidden);
  DefineMethod(R, Atomics, 'add', @AtomicsOperation, 3, OperationAdd);
  DefineMethod(R, Atomics, 'and', @AtomicsOperation, 3, OperationAnd);
  DefineMethod(R, Atomics, 'compareExchange', @AtomicsOperation, 4, OperationCompareExchange);
  DefineMethod(R, Atomics, 'exchange', @AtomicsOperation, 3, OperationExchange);
  DefineMethod(R, Atomics, 'isLockFree', @AtomicsIsLockFree, 1);
  DefineMethod(R, Atomics, 'load', @AtomicsOperation, 2, OperationLoad);
  DefineMethod(R, Atomics, 'notify', @AtomicsNotify, 3);
  DefineMethod(R, Atomics, 'or', @AtomicsOperation, 3, OperationOr);
  DefineMethod(R, Atomics, 'pause', @AtomicsPause, 0);
  DefineMethod(R, Atomics, 'store', @AtomicsOperation, 3, OperationStore);
  DefineMethod(R, Atomics, 'sub', @AtomicsOperation, 3, OperationSub);
  DefineMethod(R, Atomics, 'wait', @AtomicsWait, 4, 0);
  DefineMethod(R, Atomics, 'waitAsync', @AtomicsWait, 4, 1);
  DefineMethod(R, Atomics, 'xor', @AtomicsOperation, 3, OperationXor);
  Atomics.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Atomics'), PropertyConfigurable);
end;

end.
