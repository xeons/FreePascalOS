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
  { Where a narrow source text has a unit beyond Latin-1 (TJsSource). }
  PlaceholderUnit = #$1A;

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
  { Its arguments object is unmapped and its callee throws (strict
    code, or parameters that are not simple). }
  CodeUnmappedArguments = 65536;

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

  { The text of a script, shared by its functions (toString, lazy
    compilation, error messages). Text that is mostly Latin-1 is kept in
    one byte per unit (a bundle is nearly always ASCII), the few units
    beyond Latin-1 apart, by position, with PlaceholderUnit in their
    place; other text, and shared text, as UTF-16. Positions are 1-based,
    as in the parser. }
  TJsSource = class(TJsCell)
  private
    FNarrow: RawByteString;
    FWide: UnicodeString;
    FLength: Integer;
    { The units beyond Latin-1 of a narrow text, by ascending position. }
    FWidePositions: array of Integer;
    FWideUnits: array of WideChar;
    function FindWideUnit(Position: Integer): Integer;
    function GetText: UnicodeString;
    procedure SetText(const Value: UnicodeString);
  public
    FileName: string;
    { Built-ins an embedder wrote in JavaScript: their functions show as
      native code (Function.prototype.toString). }
    Builtin: Boolean;
    { Text is a string that lives for the process and is shared by every
      realm compiling it (an embedder's built-ins): no heap counts it and
      it is kept as it is. Set before Text. }
    SharedText: Boolean;
    function MemorySize: SizeInt; override;
    { Count units from Start, as Copy would take them. }
    function Slice(Start, Count: Integer): UnicodeString;
    { The unit at Position (1 to Length). }
    function UnitAt(Position: Integer): WideChar;
    { The whole text (a copy when kept narrow). }
    property Text: UnicodeString read GetText write SetText;
    property Length: Integer read FLength;
  end;

  TJsCode = class(TJsCell)
  public
    Instructions: array of LongInt;
    Constants: TJsValueList;
    Functions: array of TJsCode;
    { The property caches, made when the code first runs (most of a
      page's functions never do): CacheCount of them. }
    Caches: array of TJsPropertyCache;
    CacheCount: Integer;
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
    { Makes the caches; returns the bytes they take. }
    function AllocateCaches: SizeInt;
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
    { An async generator's yield*: what the await it is suspended in
      waits for (a DelegateAwait constant of Js.Interpreter), and the
      kind of the resumption the inner iterator was called for. }
    DelegateAwait: Integer;
    DelegateKind: Integer;
    { Async functions: the promise and its resolving functions. }
    Promise: TJsValue;
    ResolveFunction: TJsValue;
    RejectFunction: TJsValue;
    { Async generators: the queue of requests (an array). }
    Queue: TJsValue;
    IsAsyncGenerator: Boolean;
    { Iterator helpers (Js.Builtins.IteratorHelpers): resumed by next()
      since being made; closing on a return() that came first, when the
      helper counts as completed. }
    HelperStarted: Boolean;
    HelperClosing: Boolean;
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
{ What the compiled code of the heap takes, part by part (a debugging
  aid: webbrowse -m -v). }
function CodeCensus(Heap: TJsHeap): string;

implementation

uses
  Js.Atoms,
  Js.Bytecode,
  SysUtils;

function CodeCensus(Heap: TJsHeap): string;
var
  Cell: TJsCell;
  Code: TJsCode;
  Count, Lazy, Ran: Int64;
  Instances, Instructions, Constants, Functions, Caches, Handlers, Lines, Other: Int64;
begin
  Heap.FinishSweep;
  Count := 0;
  Lazy := 0;
  Ran := 0;
  Instances := 0;
  Instructions := 0;
  Constants := 0;
  Functions := 0;
  Caches := 0;
  Handlers := 0;
  Lines := 0;
  Other := 0;
  Cell := Heap.FirstCell;
  while Cell <> nil do
  begin
    if Cell is TJsCode then
    begin
      Code := TJsCode(Cell);
      Inc(Count);
      if (Code.Flags and CodeLazy) <> 0 then
        Inc(Lazy);
      if System.Length(Code.Caches) > 0 then
        Inc(Ran);
      Inc(Instances, Code.InstanceSize);
      Inc(Instructions, System.Length(Code.Instructions) * 4);
      Inc(Constants, System.Length(Code.Constants) * 8);
      Inc(Functions, System.Length(Code.Functions) * 8);
      Inc(Caches, System.Length(Code.Caches) * SizeOf(TJsPropertyCache));
      Inc(Handlers, System.Length(Code.Handlers) * SizeOf(TJsHandler));
      Inc(Lines, System.Length(Code.Lines) * SizeOf(TJsLineEntry));
      Inc(Other, System.Length(Code.ParameterSlots) * 4 + System.Length(Code.TemplateObjects) * 8 +
        System.Length(Code.EvalChains) * 8);
    end;
    Cell := Cell.NextCell;
  end;
  Result := Format('code: %d functions (%d not compiled yet, %d with caches); kB: instances %d, ' +
    'instructions %d, constants %d, functions %d, caches %d, handlers %d, lines %d, other %d',
    [Count, Lazy, Ran, Instances div 1024, Instructions div 1024, Constants div 1024, Functions div 1024,
    Caches div 1024, Handlers div 1024, Lines div 1024, Other div 1024]);
end;

function TJsSource.MemorySize: SizeInt;
begin
  Result := InstanceSize + System.Length(FileName);
  if not SharedText then
    Inc(Result, System.Length(FNarrow) + System.Length(FWide) * 2 + System.Length(FWidePositions) *
      (SizeOf(Integer) + SizeOf(WideChar)));
end;

procedure TJsSource.SetText(const Value: UnicodeString);
var
  Index, WideCount: Integer;
  Wide: PWideChar;
  Narrow: PAnsiChar;
begin
  FLength := System.Length(Value);
  FNarrow := '';
  FWide := '';
  FWidePositions := nil;
  FWideUnits := nil;
  if SharedText then
  begin
    FWide := Value;
    Exit;
  end;
  Wide := PWideChar(Value);
  WideCount := 0;
  for Index := 0 to FLength - 1 do
    if Ord(Wide[Index]) > $FF then
      Inc(WideCount);
  { Six bytes a unit apart: beyond a sixth of the text UTF-16 is smaller. }
  if WideCount > FLength div 6 then
  begin
    FWide := Value;
    Exit;
  end;
  SetLength(FWidePositions, WideCount);
  SetLength(FWideUnits, WideCount);
  SetLength(FNarrow, FLength);
  Narrow := PAnsiChar(FNarrow);
  WideCount := 0;
  for Index := 0 to FLength - 1 do
    if Ord(Wide[Index]) > $FF then
    begin
      Narrow[Index] := PlaceholderUnit;
      FWidePositions[WideCount] := Index + 1;
      FWideUnits[WideCount] := Wide[Index];
      Inc(WideCount);
    end
    else
      Narrow[Index] := AnsiChar(Ord(Wide[Index]));
end;

{ The index of the first unit apart at Position or after it. }
function TJsSource.FindWideUnit(Position: Integer): Integer;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := System.Length(FWidePositions);
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if FWidePositions[Middle] < Position then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Result := Low;
end;

function TJsSource.GetText: UnicodeString;
begin
  if FWide <> '' then
    Result := FWide
  else
    Result := Slice(1, FLength);
end;

function TJsSource.Slice(Start, Count: Integer): UnicodeString;
var
  Index: Integer;
  Narrow: PAnsiChar;
  Wide: PWideChar;
begin
  if Start < 1 then
  begin
    Inc(Count, Start - 1);
    Start := 1;
  end;
  if Count > FLength - Start + 1 then
    Count := FLength - Start + 1;
  if Count <= 0 then
    Exit('');
  if FWide <> '' then
    Exit(Copy(FWide, Start, Count));
  SetLength(Result, Count);
  Narrow := PAnsiChar(FNarrow) + Start - 1;
  Wide := PWideChar(Result);
  for Index := 0 to Count - 1 do
    Wide[Index] := WideChar(Ord(Narrow[Index]));
  if FWidePositions = nil then
    Exit;
  Index := FindWideUnit(Start);
  while (Index < System.Length(FWidePositions)) and (FWidePositions[Index] < Start + Count) do
  begin
    Wide[FWidePositions[Index] - Start] := FWideUnits[Index];
    Inc(Index);
  end;
end;

function TJsSource.UnitAt(Position: Integer): WideChar;
var
  Index: Integer;
begin
  if FWide <> '' then
    Exit(FWide[Position]);
  Result := WideChar(Ord(FNarrow[Position]));
  if Result = WideChar(PlaceholderUnit) then
  begin
    Index := FindWideUnit(Position);
    if (Index < System.Length(FWidePositions)) and (FWidePositions[Index] = Position) then
      Result := FWideUnits[Index];
  end;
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

function TJsCode.AllocateCaches: SizeInt;
begin
  SetLength(Caches, CacheCount);
  Result := CacheCount * SizeOf(TJsPropertyCache);
  if CacheCount > 0 then
    FillChar(Caches[0], Result, 0);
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
  { The prototype object is made in the function's own realm, whichever
    realm first looks at it. }
  if Realm <> nil then
    R := Realm;
  if (Code.Flags and CodeGenerator) <> 0 then
  begin
    if (Code.Flags and CodeAsync) <> 0 then
      Prototype := R.NewObject(R.Intrinsics[inAsyncGeneratorPrototype])
    else
      Prototype := R.NewObject(R.Intrinsics[inGeneratorPrototype]);
    DefineData(R, R.PrototypeKey, JsObjectValue(Prototype), PropertyWritable);
    Exit;
  end;
  { A sloppy function's caller and arguments (the legacy extension):
    never revealing anything, its caller least of all a strict one. }
  if (Code.Flags and (CodeStrict or CodeMethod or CodeArrow or CodeClassConstructor)) = 0 then
  begin
    DefineData(R, R.Atom(anArguments), JsNull, 0);
    DefineData(R, R.Atom(anCaller), JsUndefined, 0);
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

initialization
  NoteCodeShapingUnit('Js.Functions', {$I %DATE%} + ' ' + {$I %TIME%});
end.
