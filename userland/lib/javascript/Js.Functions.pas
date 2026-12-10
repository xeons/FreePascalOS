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
  Compiled code and the callable objects.

  TJsCode is one compiled function: its instructions, constants, nested
  functions, inline caches, exception handlers and line table. It is a
  cell: closures and the constants keep it alive.

  TJsEnvironment holds the captured variables of one scope instance;
  closures keep the environment they were made in.

  The callable objects: TJsClosure (bytecode with its environment),
  TJsNativeFunction (a Pascal callback, with a magic number and data
  for callbacks shared by several built-ins, and a method pointer for
  hosts), TJsBoundFunction (Function.prototype.bind).

  TJsSuspension is a frame put aside: a generator between next() calls,
  an async function waiting for a promise.
}
unit Js.Functions;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Shapes,
  Js.Runtime,
  Js.Objects;

const
  CodeStrict = 1;
  CodeArrow = 2;
  CodeGenerator = 4;
  CodeAsync = 8;
  CodeClassConstructor = 16;
  CodeDerivedConstructor = 32;
  CodeMethod = 64;
  CodeScript = 128;
  { new is allowed (ordinary functions and class constructors). }
  CodeConstructor = 256;
  CodeHasRest = 512;
  CodeNeedsArguments = 1024;
  CodeMappedArguments = 2048;
  CodeGetter = 4096;
  CodeSetter = 8192;
  { Not compiled yet: compiled from Lazy when first called. }
  CodeLazy = 16384;
  { Compiled from a source shared by the realms of the runtime
    (Js.SharedScripts): its inline caches do not keep their holders and
    prototypes alive. }
  CodeShared = 32768;

type
  PJsPropertyCacheExtra = ^TJsPropertyCacheExtra;

  { An inline cache: what one property access site saw last. A site
    that sees objects of several shapes gets up to three more entries
    (Extra), the oldest replaced after that. }
  TJsPropertyCache = record
    Shape: TJsShape;
    Generation: LongWord;
    Slot: Integer;
    { A property found on the prototype: where, and its shape then. }
    Holder: TJsObject;
    HolderShape: TJsShape;
    { An addition: the shape after it, and the prototype epoch then. }
    NewShape: TJsShape;
    Epoch: LongWord;
    { A property found further up the chain than the prototype (Holder
      Depth links up from Prototype, the receiver's prototype; NewShape
      is the holder's shape and Epoch the prototype shape epoch then,
      HolderShape nil); HolderAccessor when it is a getter to call.
      Prototype is nil for the other entries. }
    Depth: Byte;
    HolderAccessor: Boolean;
    Prototype: TJsObject;
    Extra: PJsPropertyCacheExtra;
  end;
  PJsPropertyCache = ^TJsPropertyCache;

  TJsPropertyCacheExtra = record
    Entries: array[0..2] of TJsPropertyCache;
    Next: Integer;
  end;

  TJsHandler = record
    StartPC: Integer;
    EndPC: Integer;
    HandlerPC: Integer;
    Register: Integer;
    EnvironmentDepth: Integer;
    IsFinally: Boolean;
  end;

  TJsLineEntry = record
    PC: Integer;
    Line: Integer;
    Column: Integer;
  end;

  { The text of a script, shared by its functions (toString). }
  TJsSource = class(TJsCell)
  public
    FileName: string;
    Text: UnicodeString;
    { Built-ins an embedder wrote in JavaScript: their functions show as
      native code (Function.prototype.toString). }
    Builtin: Boolean;
    { Text is a string that lives for the process and is shared by every
      realm compiling it (an embedder's built-ins): no heap counts it. }
    SharedText: Boolean;
    function MemorySize: SizeInt; override;
  end;

  TJsCode = class(TJsCell)
  public
    Instructions: array of LongInt;
    Constants: TJsValueList;
    Functions: array of TJsCode;
    Caches: array of TJsPropertyCache;
    Handlers: array of TJsHandler;
    Lines: array of TJsLineEntry;
    Name: TJsString;
    Source: TJsSource;
    SourceStart: Integer;
    SourceFinish: Integer;
    RegisterCount: Integer;
    ParameterCount: Integer;
    Length: Integer;
    Flags: LongWord;
    ArgumentsRegister: Integer;
    RestRegister: Integer;
    { Template objects made at each site (GetTemplateObject). }
    TemplateObjects: TJsValueList;
    { The module the code belongs to (a TJsModule; nil in scripts). }
    Module: TJsCell;
    { The scopes each direct eval call sees (TJsEvalChain). }
    EvalChains: array of TJsCell;
    { Mapped arguments: the environment slot of each parameter (-1: not
      mapped). }
    ParameterSlots: array of Integer;
    { A lazy function: where its source is and what is around it
      (TJsLazyFunction). }
    Lazy: TJsCell;
    destructor Destroy; override;
    procedure Trace(Tracer: TJsTracer); override;
    function MemorySize: SizeInt; override;
    function LineAt(PC: Integer; out Column: Integer): Integer;
  end;

  TJsEnvironment = class(TJsCell)
  public
    Parent: TJsEnvironment;
    Count: Integer;
    Slots: PJsValueArray;
    destructor Destroy; override;
    procedure Trace(Tracer: TJsTracer); override;
    function MemorySize: SizeInt; override;
  end;

  { Sealed, as is TJsNativeFunction: IsClosure and IsNativeFunction
    compare the class itself, cheaper than "is" on every call. }
  TJsClosure = class sealed(TJsObject)
  public
    Code: TJsCode;
    Environment: TJsEnvironment;
    HomeObject: TJsObject;
    { Class constructors: the instance field initializer. }
    FieldInitializer: TJsValue;
    { Field initializers: computed keys and private methods, made when
      the class was defined. }
    ClassSlots: TJsValueList;
    { The realm whose interpreter runs it (its global object and
      intrinsics). }
    Realm: TJsRealm;
    procedure Trace(Tracer: TJsTracer); override;
    procedure MaterializeLazy(R: TJsRealm); override;
  end;

  TJsNativeFunction = class;

  TJsNativeCallback = function(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
    Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
  TJsNativeMethod = function(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
    Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue of object;

  TJsNativeFunction = class sealed(TJsObject)
  public
    Callback: TJsNativeCallback;
    Method: TJsNativeMethod;
    Magic: Integer;
    Data: TJsValue;
    Data2: TJsValue;
    HostData: Pointer;
    { The realm it was made in, which its callback gets (a built-in
      function's realm, ECMAScript 10.3). }
    Realm: TJsRealm;
    procedure Trace(Tracer: TJsTracer); override;
  end;

  TJsBoundFunction = class(TJsObject)
  public
    Target: TJsValue;
    BoundThis: TJsValue;
    BoundArguments: TJsValueList;
    procedure Trace(Tracer: TJsTracer); override;
  end;

  TJsSuspensionState = (ssSuspendedStart, ssSuspendedYield, ssExecuting, ssCompleted);

  { A frame put aside, and what it is for: a generator object, or the
    state of an async function (the promise it settles). }
  TJsSuspension = class(TJsObject)
  public
    State: TJsSuspensionState;
    Code: TJsCode;
    Callee: TJsValue;
    ThisValue: TJsValue;
    NewTarget: TJsValue;
    Registers: TJsValueList;
    PC: Integer;
    Environment: TJsEnvironment;
    EnvironmentDepth: Integer;
    ArgumentCount: Integer;
    { The register a resumption's value goes to. }
    ResumeRegister: Integer;
    ResumeKind: Integer;
    { The suspending instruction, where a throw or return resumes. }
    SuspendPC: Integer;
    { Suspended in yield*: the next resumption goes to the inner iterator. }
    Delegating: Boolean;
    { Suspended in await (an async generator's driver waits for it). }
    Awaiting: Boolean;
    { Async functions: the promise and its resolving functions. }
    Promise: TJsValue;
    ResolveFunction: TJsValue;
    RejectFunction: TJsValue;
    { Async generators: the queue of requests (an array). }
    Queue: TJsValue;
    IsAsyncGenerator: Boolean;
    procedure Trace(Tracer: TJsTracer); override;
  end;

  { A frame's caught completion: an exception, or a return travelling
    through finally blocks (generator.return()). }
  TJsReturnCompletion = class(TJsCell)
  public
    Value: TJsValue;
    procedure Trace(Tracer: TJsTracer); override;
  end;

function NewEnvironment(Heap: TJsHeap; Parent: TJsEnvironment; Count: Integer): TJsEnvironment;
{ The entry of Cache to fill for objects of Shape: the first while it is
  free or for Shape, else one of the extra ones. }
function CacheEntryFor(Cache: PJsPropertyCache; Shape: TJsShape): PJsPropertyCache;
{ The extra entry for Shape (nil: none). }
function FindCacheEntry(Cache: PJsPropertyCache; Shape: TJsShape): PJsPropertyCache; inline;
function ArgumentOrUndefined(Args: PJsValueArray; ArgCount, Index: Integer): TJsValue; inline;
function JsIsCallable(Value: TJsValue): Boolean; inline;
function IsClosure(Target: TJsObject): Boolean; inline;
function IsNativeFunction(Target: TJsObject): Boolean; inline;
function JsIsConstructor(Value: TJsValue): Boolean;

implementation

function TJsSource.MemorySize: SizeInt;
begin
  Result := InstanceSize + System.Length(FileName);
  if not SharedText then
    Inc(Result, System.Length(Text) * 2);
end;

function CacheEntryFor(Cache: PJsPropertyCache; Shape: TJsShape): PJsPropertyCache;
var
  Index: Integer;
  Extra: PJsPropertyCacheExtra;
begin
  if (Cache^.Shape = nil) or (Cache^.Shape = Shape) then
    Exit(Cache);
  Extra := Cache^.Extra;
  if Extra = nil then
  begin
    New(Extra);
    FillChar(Extra^, SizeOf(TJsPropertyCacheExtra), 0);
    Cache^.Extra := Extra;
  end;
  for Index := 0 to 2 do
    if (Extra^.Entries[Index].Shape = nil) or (Extra^.Entries[Index].Shape = Shape) then
      Exit(@Extra^.Entries[Index]);
  Result := @Extra^.Entries[Extra^.Next];
  FillChar(Result^, SizeOf(TJsPropertyCache), 0);
  Extra^.Next := (Extra^.Next + 1) mod 3;
end;

function FindCacheEntry(Cache: PJsPropertyCache; Shape: TJsShape): PJsPropertyCache;
var
  Index: Integer;
begin
  for Index := 0 to 2 do
    if Cache^.Extra^.Entries[Index].Shape = Shape then
      Exit(@Cache^.Extra^.Entries[Index]);
  Result := nil;
end;

procedure MarkCacheEntry(Tracer: TJsTracer; const Entry: TJsPropertyCache; Shared: Boolean);
begin
  Tracer.MarkCell(Entry.Shape);
  Tracer.MarkCell(Entry.HolderShape);
  Tracer.MarkCell(Entry.NewShape);
  { A realm's objects: a shared code's entries naming them are cleared
    when nothing else keeps them (Js.SharedScripts). }
  if Shared then
    Exit;
  Tracer.MarkCell(Entry.Holder);
  Tracer.MarkCell(Entry.Prototype);
end;

{ TJsCode }

destructor TJsCode.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(Caches) do
    if Caches[Index].Extra <> nil then
      Dispose(Caches[Index].Extra);
  inherited Destroy;
end;

procedure TJsCode.Trace(Tracer: TJsTracer);
var
  Index, Inner: Integer;
  Shared: Boolean;
begin
  Shared := (Flags and CodeShared) <> 0;
  if System.Length(Constants) > 0 then
    Tracer.MarkValues(@Constants[0], System.Length(Constants));
  for Index := 0 to High(Functions) do
    Tracer.MarkCell(Functions[Index]);
  for Index := 0 to High(Caches) do
  begin
    MarkCacheEntry(Tracer, Caches[Index], Shared);
    if Caches[Index].Extra <> nil then
      for Inner := 0 to 2 do
        MarkCacheEntry(Tracer, Caches[Index].Extra^.Entries[Inner], Shared);
  end;
  Tracer.MarkCell(Name);
  Tracer.MarkCell(Source);
  Tracer.MarkCell(Module);
  Tracer.MarkCell(Lazy);
  for Index := 0 to High(EvalChains) do
    Tracer.MarkCell(EvalChains[Index]);
  if System.Length(TemplateObjects) > 0 then
    Tracer.MarkValues(@TemplateObjects[0], System.Length(TemplateObjects));
end;

function TJsCode.MemorySize: SizeInt;
begin
  Result := InstanceSize + System.Length(Instructions) * 4 + System.Length(Constants) * 8 +
    System.Length(Functions) * 8 + System.Length(Caches) * SizeOf(TJsPropertyCache) +
    System.Length(Handlers) * SizeOf(TJsHandler) + System.Length(Lines) * SizeOf(TJsLineEntry);
end;

function TJsCode.LineAt(PC: Integer; out Column: Integer): Integer;
var
  Low, High, Middle: Integer;
begin
  Result := 0;
  Column := 0;
  Low := 0;
  High := System.Length(Lines) - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Lines[Middle].PC <= PC then
    begin
      Result := Lines[Middle].Line;
      Column := Lines[Middle].Column;
      Low := Middle + 1;
    end
    else
      High := Middle - 1;
  end;
end;

{ TJsEnvironment }

function NewEnvironment(Heap: TJsHeap; Parent: TJsEnvironment; Count: Integer): TJsEnvironment;
var
  Index: Integer;
begin
  Result := TJsEnvironment.Create;
  Heap.Register(Result, ckEnvironment);
  Result.Parent := Parent;
  Result.Count := Count;
  if Count > 0 then
  begin
    Result.Slots := GetMem(Count * SizeOf(TJsValue));
    for Index := 0 to Count - 1 do
      Result.Slots^[Index] := JsUndefined;
    Heap.Account(Count * SizeOf(TJsValue));
  end;
end;

destructor TJsEnvironment.Destroy;
begin
  if Slots <> nil then
    FreeMem(Slots);
  inherited Destroy;
end;

procedure TJsEnvironment.Trace(Tracer: TJsTracer);
begin
  if Parent <> nil then
    Tracer.MarkCell(Parent);
  if Count > 0 then
    Tracer.MarkValues(PJsValue(Slots), Count);
end;

function TJsEnvironment.MemorySize: SizeInt;
begin
  Result := InstanceSize + Count * SizeOf(TJsValue);
end;

{ TJsClosure }

function IsClosure(Target: TJsObject): Boolean;
begin
  Result := Target.ClassType = TJsClosure;
end;

function IsNativeFunction(Target: TJsObject): Boolean;
begin
  Result := Target.ClassType = TJsNativeFunction;
end;

procedure TJsClosure.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkCell(Code);
  if Environment <> nil then
    Tracer.MarkCell(Environment);
  if HomeObject <> nil then
    Tracer.MarkCell(HomeObject);
  Tracer.MarkValue(FieldInitializer);
  if System.Length(ClassSlots) > 0 then
    Tracer.MarkValues(@ClassSlots[0], System.Length(ClassSlots));
end;

procedure TJsClosure.MaterializeLazy(R: TJsRealm);
var
  Prototype: TJsObject;
begin
  inherited MaterializeLazy(R);
  if (Code.Flags and CodeGenerator) <> 0 then
  begin
    if (Code.Flags and CodeAsync) <> 0 then
      Prototype := R.NewObject(R.Intrinsics[inAsyncGeneratorPrototype])
    else
      Prototype := R.NewObject(R.Intrinsics[inGeneratorPrototype]);
    DefineData(R, R.PrototypeKey, JsObjectValue(Prototype), PropertyWritable);
    Exit;
  end;
  Prototype := R.NewPlainObject;
  Prototype.DefineData(R, R.ConstructorKey, JsObjectValue(Self), PropertyHidden);
  DefineData(R, R.PrototypeKey, JsObjectValue(Prototype), PropertyWritable);
end;

{ TJsNativeFunction }

procedure TJsNativeFunction.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkValue(Data);
  Tracer.MarkValue(Data2);
end;

{ TJsBoundFunction }

procedure TJsBoundFunction.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkValue(Target);
  Tracer.MarkValue(BoundThis);
  if System.Length(BoundArguments) > 0 then
    Tracer.MarkValues(@BoundArguments[0], System.Length(BoundArguments));
end;

{ TJsSuspension }

procedure TJsSuspension.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkCell(Code);
  Tracer.MarkValue(Callee);
  Tracer.MarkValue(ThisValue);
  Tracer.MarkValue(NewTarget);
  if System.Length(Registers) > 0 then
    Tracer.MarkValues(@Registers[0], System.Length(Registers));
  if Environment <> nil then
    Tracer.MarkCell(Environment);
  Tracer.MarkValue(Promise);
  Tracer.MarkValue(ResolveFunction);
  Tracer.MarkValue(RejectFunction);
  Tracer.MarkValue(Queue);
end;

procedure TJsReturnCompletion.Trace(Tracer: TJsTracer);
begin
  Tracer.MarkValue(Value);
end;

function ArgumentOrUndefined(Args: PJsValueArray; ArgCount, Index: Integer): TJsValue;
begin
  if Index < ArgCount then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

function JsIsCallable(Value: TJsValue): Boolean;
begin
  Result := JsIsObject(Value) and ((JsAsObject(Value).ObjectFlags and ObjectCallable) <> 0);
end;

function JsIsConstructor(Value: TJsValue): Boolean;
begin
  Result := JsIsObject(Value) and ((JsAsObject(Value).ObjectFlags and ObjectConstructor) <> 0);
end;

end.
