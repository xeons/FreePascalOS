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
  The iterator objects of the built-ins: %IteratorPrototype%, array
  iterators (keys, values, entries over any array-like) and string
  iterators (by code point), Iterator with Iterator.from, and the
  methods of Iterator.prototype that consume the iterator (reduce,
  toArray, forEach, some, every, find, includes); the lazy helpers are
  Js.Builtins.IteratorHelpers'.

  The array iterator's next is marked (Magic $A11) so that for-of and
  spreading recognise it untouched and walk plain arrays directly.
}
unit Js.Builtins.Iterators;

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
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.ArrayBuffers,
  Js.Interpreter;

const
  IterateKeys = 0;
  IterateValues = 1;
  IterateEntries = 2;
  ArrayIteratorNextMagic = $A11;

type
  TJsArrayIterator = class(TJsObject)
  public
    Target: TJsValue;
    Position: Int64;
    IterationKind: Integer;
    Done: Boolean;
    procedure Trace(Tracer: TJsTracer); override;
  end;

  TJsStringIterator = class(TJsObject)
  public
    Text: TJsString;
    Position: Integer;
    procedure Trace(Tracer: TJsTracer); override;
  end;

procedure InstallIterators(R: TJsInterpreterRealm);
function CreateArrayIterator(R: TJsRealm; Target: TJsValue; Kind: Integer): TJsValue;
function CreateStringIterator(R: TJsRealm; Text: TJsString): TJsValue;

implementation

procedure TJsArrayIterator.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkValue(Target);
end;

procedure TJsStringIterator.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkCell(Text);
end;

function CreateArrayIterator(R: TJsRealm; Target: TJsValue; Kind: Integer): TJsValue;
var
  Iterator: TJsArrayIterator;
begin
  Iterator := TJsArrayIterator(R.NewObjectOfClass(TJsArrayIterator, R.Intrinsics[inArrayIteratorPrototype],
    ocIterator));
  Iterator.Target := Target;
  Iterator.IterationKind := Kind;
  Result := JsObjectValue(Iterator);
end;

function CreateStringIterator(R: TJsRealm; Text: TJsString): TJsValue;
var
  Iterator: TJsStringIterator;
begin
  Iterator := TJsStringIterator(R.NewObjectOfClass(TJsStringIterator, R.Intrinsics[inStringIteratorPrototype],
    ocIterator));
  Iterator.Text := Text;
  Result := JsObjectValue(Iterator);
end;

function IteratorPrototypeIterator(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := This;
end;

function ArrayIteratorNext(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Iterator: TJsArrayIterator;
  Target: TJsObject;
  Length: Int64;
  Value, Entry: TJsValue;
  Index: Int64;
  Pair: TJsArray;
begin
  if not JsIsObject(This) or not (JsAsObject(This) is TJsArrayIterator) then
    Exit(R.ThrowTypeError('next method called on incompatible receiver'));
  Iterator := TJsArrayIterator(JsAsObject(This));
  if Iterator.Done then
    Exit(CreateIterResult(R, JsUndefined, True));
  Target := JsAsObject(Iterator.Target);
  if Target is TJsTypedArray then
  begin
    if TJsTypedArray(Target).IsOutOfBounds then
      Exit(R.ThrowTypeError('Cannot perform %ArrayIteratorPrototype%.next on a detached ArrayBuffer'));
    Length := TJsTypedArray(Target).CurrentLength;
  end
  else if not LengthOfArrayLike(R, Target, Length) then
    Exit(JsException);
  Index := Iterator.Position;
  if Index >= Length then
  begin
    Iterator.Done := True;
    Iterator.Target := JsUndefined;
    Exit(CreateIterResult(R, JsUndefined, True));
  end;
  Iterator.Position := Index + 1;
  if Iterator.IterationKind = IterateKeys then
    Exit(CreateIterResult(R, JsNumber(Index), False));
  if (Index < Target.ElementCount) and (Target.Elements^[Index] <> JsHole) and
    ((Target.ObjectFlags and ObjectExotic) = 0) then
    Value := Target.Elements^[Index]
  else
  begin
    Value := Target.Get(R, IndexKey(R, Index), JsObjectValue(Target));
    if Value = JsException then
      Exit(JsException);
  end;
  if Iterator.IterationKind = IterateValues then
    Exit(CreateIterResult(R, Value, False));
  Pair := R.NewArray(0);
  Pair.CreateDataProperty(R, JsInteger(0), JsNumber(Index));
  Pair.CreateDataProperty(R, JsInteger(1), Value);
  Entry := JsObjectValue(Pair);
  Result := CreateIterResult(R, Entry, False);
end;

function StringIteratorNext(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Iterator: TJsStringIterator;
  Text: TJsString;
  First, Second: Word;
  Count: Integer;
begin
  if not JsIsObject(This) or not (JsAsObject(This) is TJsStringIterator) then
    Exit(R.ThrowTypeError('next method called on incompatible receiver'));
  Iterator := TJsStringIterator(JsAsObject(This));
  Text := Iterator.Text;
  if (Text = nil) or (Iterator.Position >= Text.Length) then
  begin
    Iterator.Text := nil;
    Exit(CreateIterResult(R, JsUndefined, True));
  end;
  Text.Flatten(R.Heap);
  First := Text.CharAt(Iterator.Position);
  Count := 1;
  if (First >= $D800) and (First <= $DBFF) and (Iterator.Position + 1 < Text.Length) then
  begin
    Second := Text.CharAt(Iterator.Position + 1);
    if (Second >= $DC00) and (Second <= $DFFF) then
      Count := 2;
  end;
  if Count = 1 then
    Result := CreateIterResult(R, JsStringValue(R.Runtime.CharacterString(First)), False)
  else
    Result := CreateIterResult(R, JsStringValue(SubString(R.Heap, Text, Iterator.Position, 2)), False);
  Inc(Iterator.Position, Count);
end;

{ The methods of Iterator.prototype that consume the iterator, and
  Iterator.from }

{ The iterator record of an object: its next method read (after the
  arguments are checked: an argument refused closes the iterator). }
function GetIteratorDirect(R: TJsRealm; Value: TJsValue; out Iterator: TJsIteratorRecord): Boolean;
begin
  Iterator.Iterator := Value;
  Iterator.Done := False;
  Iterator.NextMethod := JsAsObject(Value).GetValue(R, R.Atom(anNext));
  Result := Iterator.NextMethod <> JsException;
end;

{ IteratorClose with a throw completion: the iterator is closed
  (whatever its return() does is ignored), then the error is thrown. }
function CloseAndThrow(R: TJsRealm; const Iterator: TJsValue; Kind: TJsErrorKind; const Message: string): TJsValue;
begin
  IteratorClose(R, Iterator, True);
  Result := R.ThrowError(Kind, Message);
end;

const
  ConsumeReduce = 0;
  ConsumeToArray = 1;
  ConsumeForEach = 2;
  ConsumeSome = 3;
  ConsumeEvery = 4;
  ConsumeFind = 5;

{ reduce, toArray, forEach, some, every, find (Magic: Consume*). }
function IteratorConsume(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Iterator: TJsIteratorRecord;
  Value, Outcome, Accumulator: TJsValue;
  Collected: TJsArray;
  Counter: Int64;
  Pair: array[0..2] of TJsValue;
  HasAccumulator, Stop: Boolean;
  Mark: Integer;
begin
  if not JsIsObject(This) then
    Exit(R.ThrowTypeError('Iterator method called on non-object'));
  if (Callee.Magic <> ConsumeToArray) and not JsIsCallable(Arg(Args, ArgCount, 0)) then
    Exit(CloseAndThrow(R, This, ekType, ValueToPascal(R, Arg(Args, ArgCount, 0)) + ' is not a function'));
  if not GetIteratorDirect(R, This, Iterator) then
    Exit(JsException);
  Collected := nil;
  Accumulator := JsUndefined;
  HasAccumulator := (Callee.Magic = ConsumeReduce) and (ArgCount > 1);
  if HasAccumulator then
    Accumulator := Args^[1];
  if Callee.Magic = ConsumeToArray then
    Collected := R.NewArray(0);
  Mark := R.Runtime.PushRoot(JsObjectValue(Collected));
  R.Runtime.PushRoot(Accumulator);
  try
    Counter := 0;
    while IteratorStep(R, Iterator, Value) do
    begin
      case Callee.Magic of
        ConsumeReduce:
          begin
            if not HasAccumulator then
            begin
              Accumulator := Value;
              R.Runtime.SetRoot(Mark + 1, Accumulator);
              HasAccumulator := True;
              Inc(Counter);
              Continue;
            end;
            Pair[0] := Accumulator;
            Pair[1] := Value;
            Pair[2] := JsNumber(Counter);
            Accumulator := R.Call(Args^[0], JsUndefined, @Pair[0], 3);
            if Accumulator = JsException then
            begin
              IteratorClose(R, Iterator.Iterator, True);
              Exit(JsException);
            end;
            R.Runtime.SetRoot(Mark + 1, Accumulator);
          end;
        ConsumeToArray:
          AppendElement(R, Collected, Value);
      else
        Pair[0] := Value;
        Pair[1] := JsNumber(Counter);
        Outcome := R.Call(Args^[0], JsUndefined, @Pair[0], 2);
        if Outcome = JsException then
        begin
          IteratorClose(R, Iterator.Iterator, True);
          Exit(JsException);
        end;
        case Callee.Magic of
          ConsumeSome, ConsumeFind: Stop := ToBoolean(Outcome);
          ConsumeEvery: Stop := not ToBoolean(Outcome);
        else
          Stop := False;
        end;
        if Stop then
        begin
          if not IteratorClose(R, Iterator.Iterator, False) then
            Exit(JsException);
          case Callee.Magic of
            ConsumeSome: Exit(JsTrue);
            ConsumeEvery: Exit(JsFalse);
          else
            Exit(Value);
          end;
        end;
      end;
      Inc(Counter);
    end;
    if R.HasException then
      Exit(JsException);
    case Callee.Magic of
      ConsumeReduce:
        if not HasAccumulator then
          Exit(R.ThrowTypeError('Reduce of empty iterator with no initial value'))
        else
          Result := Accumulator;
      ConsumeToArray: Result := JsObjectValue(Collected);
      ConsumeSome: Result := JsFalse;
      ConsumeEvery: Result := JsTrue;
    else
      Result := JsUndefined;
    end;
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ includes(searchElement, skippedElements): skippedElements an integral
  Number or an infinity, from 0 to 2^53 - 1 (+Infinity: nothing is
  compared). }
function IteratorIncludes(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Iterator: TJsIteratorRecord;
  Skipped, Value: TJsValue;
  ToSkip, Count: Double;
begin
  if not JsIsObject(This) then
    Exit(R.ThrowTypeError('Iterator.prototype.includes called on non-object'));
  Skipped := Arg(Args, ArgCount, 1);
  ToSkip := 0;
  if Skipped <> JsUndefined then
  begin
    if not JsIsNumber(Skipped) then
      Exit(CloseAndThrow(R, This, ekType, 'skippedElements must be a number'));
    ToSkip := JsNumberValue(Skipped);
    if IsNaNDouble(ToSkip) or (IsFiniteDouble(ToSkip) and (Int(ToSkip) <> ToSkip)) then
      Exit(CloseAndThrow(R, This, ekType, 'skippedElements must be an integral number'));
  end;
  if ToSkip < 0 then
    Exit(CloseAndThrow(R, This, ekRange, 'skippedElements must not be negative'));
  if IsFiniteDouble(ToSkip) and (ToSkip > 9007199254740991.0) then
    Exit(CloseAndThrow(R, This, ekRange, 'skippedElements must not be above 2^53 - 1'));
  if not GetIteratorDirect(R, This, Iterator) then
    Exit(JsException);
  Count := 0;
  while IteratorStep(R, Iterator, Value) do
  begin
    if Count < ToSkip then
      Count := Count + 1
    else if SameValueZero(Value, Arg(Args, ArgCount, 0), R.Heap) then
    begin
      if not IteratorClose(R, Iterator.Iterator, False) then
        Exit(JsException);
      Exit(JsTrue);
    end;
  end;
  if R.HasException then
    Exit(JsException);
  Result := JsFalse;
end;

type
  { What Iterator.from gives for an iterator not inheriting from
    Iterator.prototype (%WrapForValidIteratorPrototype%). }
  TJsIteratorWrapper = class(TJsObject)
  public
    Iterated: TJsIteratorRecord;
    procedure Trace(Tracer: TJsTracer); override;
  end;

procedure TJsIteratorWrapper.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkValue(Iterated.Iterator);
  Tracer.MarkValue(Iterated.NextMethod);
end;

function IteratorFrom(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Value, Method, Made: TJsValue;
  Walk: TJsObject;
  Wrapper: TJsIteratorWrapper;
  Iterator: TJsIteratorRecord;
begin
  { GetIteratorFlattenable, strings iterated. }
  Value := Arg(Args, ArgCount, 0);
  if not JsIsObject(Value) and not JsIsString(Value) then
    Exit(R.ThrowTypeError(ValueToPascal(R, Value) + ' is not an iterator or an iterable'));
  Method := GetMethod(R, Value, R.Runtime.SymbolValue(wsIterator));
  if Method = JsException then
    Exit(JsException);
  Made := Value;
  if Method <> JsUndefined then
  begin
    Made := R.Call(Method, Value, nil, 0);
    if Made = JsException then
      Exit(JsException);
  end;
  if not JsIsObject(Made) then
    Exit(R.ThrowTypeError('The iterator is not an object'));
  if not GetIteratorDirect(R, Made, Iterator) then
    Exit(JsException);
  { OrdinaryHasInstance(%Iterator%, iterator): it is given as it is. }
  Walk := JsAsObject(Made);
  while True do
  begin
    if not Walk.GetPrototype(R, Walk) then
      Exit(JsException);
    if Walk = nil then
      Break;
    if Walk = R.Intrinsics[inIteratorPrototype] then
      Exit(Made);
  end;
  Wrapper := TJsIteratorWrapper(R.NewObjectOfClass(TJsIteratorWrapper,
    R.Intrinsics[inWrapForValidIteratorPrototype], ocObject));
  Wrapper.Iterated := Iterator;
  Result := JsObjectValue(Wrapper);
end;

function ThisWrapper(R: TJsRealm; const This: TJsValue; out Wrapper: TJsIteratorWrapper): Boolean;
begin
  Wrapper := nil;
  Result := JsIsObject(This) and (JsAsObject(This) is TJsIteratorWrapper);
  if Result then
    Wrapper := TJsIteratorWrapper(JsAsObject(This))
  else
    R.ThrowTypeError('Iterator wrapper method called on incompatible receiver ' + ValueToPascal(R, This));
end;

function WrapperNext(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Wrapper: TJsIteratorWrapper;
begin
  if not ThisWrapper(R, This, Wrapper) then
    Exit(JsException);
  Result := R.Call(Wrapper.Iterated.NextMethod, Wrapper.Iterated.Iterator, nil, 0);
end;

function WrapperReturn(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Wrapper: TJsIteratorWrapper;
  Method: TJsValue;
begin
  if not ThisWrapper(R, This, Wrapper) then
    Exit(JsException);
  Method := GetMethod(R, Wrapper.Iterated.Iterator, R.Atom(anReturn));
  if Method = JsException then
    Exit(JsException);
  if Method = JsUndefined then
    Exit(CreateIterResult(R, JsUndefined, True));
  Result := R.Call(Method, Wrapper.Iterated.Iterator, nil, 0);
end;

function IteratorConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Prototype: TJsObject;
begin
  if (NewTarget = JsUndefined) or (NewTarget = JsObjectValue(Callee)) then
    Exit(R.ThrowTypeError('Abstract class Iterator not directly constructable'));
  Prototype := PrototypeFromConstructor(R, NewTarget, inIteratorPrototype);
  if Prototype = nil then
    Exit(JsException);
  Result := JsObjectValue(R.NewObject(Prototype));
end;

{ Iterator.prototype.constructor and [Symbol.toStringTag] are accessors
  (the getter's Data: the value; the setter's Data2: the key) whose
  setter defines the property on the receiver, never on
  Iterator.prototype itself (SetterThatIgnoresPrototypeProperties). }
function IteratorPrototypeGetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := Callee.Data;
end;

function IteratorPrototypeSetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Descriptor: TJsPropertyDescriptor;
  Found: Integer;
begin
  if not JsIsObject(This) then
    Exit(R.ThrowTypeError('Iterator.prototype setter called on non-object'));
  if JsAsObject(This) = R.Intrinsics[inIteratorPrototype] then
    Exit(R.ThrowTypeError('Cannot assign to a read only property of Iterator.prototype'));
  Found := JsAsObject(This).GetOwnProperty(R, Callee.Data2, Descriptor);
  if Found < 0 then
    Exit(JsException);
  if Found = 0 then
  begin
    if JsAsObject(This).DefineOwnProperty(R, Callee.Data2, DataDescriptor(Arg(Args, ArgCount, 0),
      PropertyWritable or PropertyEnumerable or PropertyConfigurable), True) < 0 then
      Exit(JsException);
  end
  else if not SetPropertyByKey(R, This, Callee.Data2, Arg(Args, ArgCount, 0), True) then
    Exit(JsException);
  Result := JsUndefined;
end;

procedure DefineIgnoringAccessor(R: TJsRealm; Prototype: TJsObject; Key, Value: TJsValue);
var
  Getter, Setter: TJsNativeFunction;
begin
  Getter := NewNativeFunctionWithKey(R, Key, @IteratorPrototypeGetter, 0);
  SetFunctionName(R, Getter, Key, 'get');
  Getter.Data := Value;
  Setter := NewNativeFunctionWithKey(R, Key, @IteratorPrototypeSetter, 1);
  SetFunctionName(R, Setter, Key, 'set');
  Setter.Data2 := Key;
  Prototype.DefineAccessor(R, Key, JsObjectValue(Getter), JsObjectValue(Setter), PropertyConfigurable);
end;

procedure InstallIterators(R: TJsInterpreterRealm);
var
  IteratorPrototype, WrapperPrototype: TJsObject;
  Next: TJsNativeFunction;
  Constructor_: TJsNativeFunction;
begin
  IteratorPrototype := R.Intrinsics[inIteratorPrototype];
  DefineSymbolMethod(R, IteratorPrototype, wsIterator, '[Symbol.iterator]', @IteratorPrototypeIterator, 0);
  DefineSymbolMethod(R, R.Intrinsics[inAsyncIteratorPrototype], wsAsyncIterator, '[Symbol.asyncIterator]',
    @IteratorPrototypeIterator, 0);
  Next := NewNativeFunction(R, 'next', @ArrayIteratorNext, 0, ArrayIteratorNextMagic);
  R.Intrinsics[inArrayIteratorPrototype].DefineData(R, R.Atom(anNext), JsObjectValue(Next), PropertyHidden);
  R.Intrinsics[inArrayIteratorPrototype].DefineData(R, R.Runtime.SymbolValue(wsToStringTag),
    R.NewString('Array Iterator'), PropertyConfigurable);
  DefineMethod(R, R.Intrinsics[inStringIteratorPrototype], 'next', @StringIteratorNext, 0);
  R.Intrinsics[inStringIteratorPrototype].DefineData(R, R.Runtime.SymbolValue(wsToStringTag),
    R.NewString('String Iterator'), PropertyConfigurable);
  { Iterator (its lazy helpers are Js.Builtins.IteratorHelpers'). }
  Constructor_ := DefineConstructor(R, R.GlobalObject, 'Iterator', @IteratorConstructor, 0, IteratorPrototype);
  DefineIgnoringAccessor(R, IteratorPrototype, R.ConstructorKey, JsObjectValue(Constructor_));
  DefineIgnoringAccessor(R, IteratorPrototype, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Iterator'));
  DefineMethod(R, Constructor_, 'from', @IteratorFrom, 1);
  WrapperPrototype := R.Intrinsics[inWrapForValidIteratorPrototype];
  DefineMethod(R, WrapperPrototype, 'next', @WrapperNext, 0);
  DefineMethod(R, WrapperPrototype, 'return', @WrapperReturn, 0);
  DefineMethod(R, IteratorPrototype, 'reduce', @IteratorConsume, 1, ConsumeReduce);
  DefineMethod(R, IteratorPrototype, 'toArray', @IteratorConsume, 0, ConsumeToArray);
  DefineMethod(R, IteratorPrototype, 'forEach', @IteratorConsume, 1, ConsumeForEach);
  DefineMethod(R, IteratorPrototype, 'some', @IteratorConsume, 1, ConsumeSome);
  DefineMethod(R, IteratorPrototype, 'every', @IteratorConsume, 1, ConsumeEvery);
  DefineMethod(R, IteratorPrototype, 'find', @IteratorConsume, 1, ConsumeFind);
  DefineMethod(R, IteratorPrototype, 'includes', @IteratorIncludes, 1);
end;

end.
