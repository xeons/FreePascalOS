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
  Built-ins written in JavaScript: those whose algorithm is mostly
  awaiting or yielding (Array.fromAsync here, the iterator helpers in
  Js.Builtins.IteratorHelpers). A source is a function expression,
  compiled once per runtime (Js.SharedScripts) and run when a realm is
  made: it is called with the intrinsics it needs (taken before any
  script can replace them) and a few native helpers, and returns the
  built-in functions.
}
unit Js.Builtins.SelfHosted;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Interpreter;

procedure InstallSelfHosted(R: TJsInterpreterRealm);
{ Runs Source (the same string object each time: a unit's variable) and
  calls the function it gives with Helpers: what that returns, or
  JsException (taken) when it fails. }
function RunSelfHosted(R: TJsInterpreterRealm; const Source: UnicodeString; const FileName: string;
  const Helpers: array of TJsValue): TJsValue;

implementation

uses
  SysUtils,
  Js.Strings,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.SharedScripts,
  Js.Compiler;

const
  FromAsyncText =
    '(function (defineProperty, construct, apply, TypeError, asyncIteratorSymbol, iteratorSymbol, isConstructor,' +
    ' toLength, toObject, arrayCreate) {'#10 +
    '  "use strict";'#10 +
    '  async function fromAsync(asyncItems, mapfn = undefined, thisArg = undefined) {'#10 +
    '    const C = this;'#10 +
    '    const mapping = mapfn !== undefined;'#10 +
    '    if (mapping && typeof mapfn !== "function") throw new TypeError(String(mapfn) + " is not a function");'#10 +
    '    if (asyncItems === null || asyncItems === undefined)'#10 +
    '      throw new TypeError("Array.fromAsync requires an iterable or an array-like object");'#10 +
    '    const usingAsync = asyncItems[asyncIteratorSymbol];'#10 +
    '    const usingSync = usingAsync === undefined || usingAsync === null ? asyncItems[iteratorSymbol] : undefined;'#10 +
    '    if ((usingAsync !== undefined && usingAsync !== null) || (usingSync !== undefined && usingSync !== null)) {'#10 +
    '      const result = isConstructor(C) ? construct(C, []) : arrayCreate(0);'#10 +
    // The method was got once: for await is given an iterable that only
    // hands out the iterator it makes.
    '      const iterable = usingAsync !== undefined && usingAsync !== null ?'#10 +
    '        { __proto__: null, [asyncIteratorSymbol]: () => apply(usingAsync, asyncItems, []) } :'#10 +
    '        { __proto__: null, [iteratorSymbol]: () => apply(usingSync, asyncItems, []) };'#10 +
    '      let k = 0;'#10 +
    '      for await (const value of iterable) {'#10 +
    '        const mapped = mapping ? await apply(mapfn, thisArg, [value, k]) : value;'#10 +
    '        defineProperty(result, k, { value: mapped, writable: true, enumerable: true, configurable: true });'#10 +
    '        k++;'#10 +
    '      }'#10 +
    '      result.length = k;'#10 +
    '      return result;'#10 +
    '    }'#10 +
    '    const arrayLike = toObject(asyncItems);'#10 +
    '    const length = toLength(arrayLike.length);'#10 +
    '    const result = isConstructor(C) ? construct(C, [length]) : arrayCreate(length);'#10 +
    '    for (let k = 0; k < length; k++) {'#10 +
    '      const value = await arrayLike[k];'#10 +
    '      const mapped = mapping ? await apply(mapfn, thisArg, [value, k]) : value;'#10 +
    '      defineProperty(result, k, { value: mapped, writable: true, enumerable: true, configurable: true });'#10 +
    '    }'#10 +
    '    result.length = length;'#10 +
    '    return result;'#10 +
    '  }'#10 +
    '  return { fromAsync };'#10 +
    '})';

function HelperIsConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsBoolean(JsIsConstructor(Arg(Args, ArgCount, 0)));
end;

function HelperToLength(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Length: Int64;
begin
  if not ToLength(R, Arg(Args, ArgCount, 0), Length) then
    Exit(JsException);
  Result := JsNumber(Length);
end;

function HelperToObject(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := ToObject(R, Arg(Args, ArgCount, 0));
end;

function HelperArrayCreate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Created: TJsArray;
  Length: Double;
begin
  Created := R.NewArray(0);
  Length := JsNumberValue(Arg(Args, ArgCount, 0));
  if Length > 4294967295.0 then
    Exit(R.ThrowRangeError('Invalid array length'));
  Created.ArrayLength := Trunc(Length);
  Result := JsObjectValue(Created);
end;

var
  FromAsyncSource: UnicodeString;

function RunSelfHosted(R: TJsInterpreterRealm; const Source: UnicodeString; const FileName: string;
  const Helpers: array of TJsValue): TJsValue;
var
  Code: TJsCode;
  Factory, Value: TJsValue;
  Mark: Integer;
begin
  { The helpers are roots before anything is allocated: compiling and
    running the source can collect, and a helper made just before is
    held by nothing else (it would be swept while the factory's
    environment keeps it). }
  Mark := R.Runtime.RootMark;
  for Value in Helpers do
    R.Runtime.PushRoot(Value);
  Code := SharedScriptsOf(R.Runtime).Find(Source, FileName);
  if Code = nil then
  begin
    Code := CompileScript(R, Source, FileName, True, True);
    if Code.Source <> nil then
      Code.Source.Builtin := True;
    SharedScriptsOf(R.Runtime).Add(Source, FileName, Code);
  end;
  Factory := R.RunScript(Code);
  if Factory = JsException then
  begin
    R.Runtime.TakeException;
    R.Runtime.PopRoots(Mark);
    Exit(JsException);
  end;
  R.Runtime.PushRoot(Factory);
  if Length(Helpers) = 0 then
    Result := R.Call(Factory, JsUndefined, nil, 0)
  else
    Result := R.Call(Factory, JsUndefined, @Helpers[0], Length(Helpers));
  if Result = JsException then
    R.Runtime.TakeException;
  R.Runtime.PopRoots(Mark);
end;

procedure InstallSelfHosted(R: TJsInterpreterRealm);
var
  Builtins, Value: TJsValue;
  Helpers: array[0..9] of TJsValue;
  Mark: Integer;
  ObjectConstructor, Reflect, SymbolConstructor: TJsObject;
begin
  Mark := R.Runtime.RootMark;
  try
    ObjectConstructor := JsAsObject(R.GlobalObject.GetValue(R, R.Intern('Object')));
    Reflect := JsAsObject(R.GlobalObject.GetValue(R, R.Intern('Reflect')));
    SymbolConstructor := JsAsObject(R.GlobalObject.GetValue(R, R.Intern('Symbol')));
    Helpers[0] := ObjectConstructor.GetValue(R, R.Intern('defineProperty'));
    Helpers[1] := Reflect.GetValue(R, R.Intern('construct'));
    Helpers[2] := Reflect.GetValue(R, R.Intern('apply'));
    Helpers[3] := R.GlobalObject.GetValue(R, R.Intern('TypeError'));
    Helpers[4] := SymbolConstructor.GetValue(R, R.Intern('asyncIterator'));
    Helpers[5] := SymbolConstructor.GetValue(R, R.Intern('iterator'));
    { Each native helper is a root as soon as it is made: the next one's
      allocation can collect. }
    Helpers[6] := JsObjectValue(NewNativeFunction(R, 'isConstructor', @HelperIsConstructor, 1));
    R.Runtime.PushRoot(Helpers[6]);
    Helpers[7] := JsObjectValue(NewNativeFunction(R, 'toLength', @HelperToLength, 1));
    R.Runtime.PushRoot(Helpers[7]);
    Helpers[8] := JsObjectValue(NewNativeFunction(R, 'toObject', @HelperToObject, 1));
    R.Runtime.PushRoot(Helpers[8]);
    Helpers[9] := JsObjectValue(NewNativeFunction(R, 'arrayCreate', @HelperArrayCreate, 1));
    R.Runtime.PushRoot(Helpers[9]);
    Builtins := RunSelfHosted(R, FromAsyncSource, '<builtin>', Helpers);
    if Builtins = JsException then
      Exit;
    R.Runtime.PushRoot(Builtins);
    Value := JsAsObject(Builtins).GetValue(R, R.Intern('fromAsync'));
    { A built-in function, not an async one, for what it looks like. }
    JsAsObject(Value).SetPrototype(R, R.Intrinsics[inFunctionPrototype]);
    R.Intrinsics[inArray].DefineData(R, R.Intern('fromAsync'), Value, PropertyHidden);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

initialization
  FromAsyncSource := UnicodeString(FromAsyncText);
end.
