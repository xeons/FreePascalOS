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
  The interpreter, and the realm that runs code.

  One value stack holds the registers of every frame; its capacity is
  fixed when the realm is made, so pointers into it (the arguments a
  native function is given) stay valid however deep the calls go. The
  frames are records in an array, also fixed in size (MaximumFrames:
  the deepest recursion; deeper calls throw a RangeError).

  Run executes frames until the frame it was entered with returns: a
  call from JavaScript to JavaScript pushes a frame and carries on in
  the same loop (no Pascal recursion); calls from Pascal (natives
  calling back, getters, the embedding API) enter Run again.

  An exception is JsException returned by a helper, the thrown value in
  the runtime. The loop then looks for a handler covering the faulting
  instruction in the frame (the innermost first), restores the
  environment depth the handler expects and jumps to it, or pops the
  frame and tries the caller. A return travelling through finally
  blocks (generator.return()) is a TJsReturnCompletion thrown that only
  finally handlers take. Termination (an interrupt, the memory limit)
  skips every handler.

  Generators and async functions run as frames of their own Run; at a
  yield or await the frame's registers are copied into its suspension
  and Run returns; resuming copies them back and enters Run again.

  Safe points - loop back edges and frame entries - are where the
  collector runs, the interrupt flag is checked and the memory limit
  enforced.
}
unit Js.Interpreter;

{$mode objfpc}{$H+}
{$R-}{$Q-}
{$goto on}

interface

uses
  SysUtils,
  Math,
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Symbols,
  Js.Atoms,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.BigIntegers,
  Js.Conversions,
  Js.Operations,
  Js.Promises,
  Js.ArrayBuffers,
  Js.ModuleRecords,
  Js.Arguments,
  Js.GlobalDeclarations,
  Js.Bytecode;

const
  FrameConstruct = 1;
  FrameBase = 2;

  ResumeNext = 0;
  ResumeThrow = 1;
  ResumeReturn = 2;

  { What an async generator's yield* is suspended in await for. }
  DelegateAwaitNone = 0;
  { The inner iterator's result (of the call DelegateKind names). }
  DelegateAwaitResult = 1;
  { The value the generator was resumed with to return. }
  DelegateAwaitReturnValue = 2;
  { The value it returns with (the inner iterator's last value, or the
    one it was resumed with when the iterator has no return method). }
  DelegateAwaitReturn = 3;
  { The result of closing an iterator that has no throw method. }
  DelegateAwaitClose = 4;

  DefaultStackCapacity = 256 * 1024;
  DefaultMaximumFrames = 5000;
  DefaultMaximumRunDepth = 300;

type
  { What one step of an async generator's yield* did. }
  TJsDelegateStep = (dsException, dsDone, dsYield, dsAwait);

  TJsFrame = record
    Code: TJsCode;
    Callee: TJsObject;
    Environment: TJsEnvironment;
    NewTarget: TJsValue;
    Suspension: TJsSuspension;
    Base: Integer;
    PC: Integer;
    ReturnRegister: Integer;
    ArgumentCount: Integer;
    EnvironmentDepth: Integer;
    Flags: Integer;
    SavedTop: Integer;
  end;
  PJsFrame = ^TJsFrame;
  TJsFrameArray = array[0..(MaxInt div SizeOf(TJsFrame)) - 1] of TJsFrame;
  PJsFrameArray = ^TJsFrameArray;

  TJsExitKind = (exReturn, exSuspend);

  { Where console output goes (the host's choice). }
  TJsConsoleWriter = procedure(const Text: string; IsError: Boolean) of object;

  { The iteration state of a for-in loop. }
  TJsForInIterator = class(TJsObject)
  public
    Target: TJsObject;
    Keys: TJsValueList;
    Position: Integer;
    procedure Trace(Tracer: TJsTracer); override;
  end;

  { The register stacks and frame arrays of a runtime's realms: a realm
    holds one only while it runs (a frame's realm entered from its
    parent's script takes another), so a page of many frames commits a
    few stacks rather than one per realm. A few idle ones are kept. }
  TJsStackPool = class
  private
    type
      TIdleStack = record
        Stack: PJsValue;
        Frames: PJsFrameArray;
        Capacity, MaximumFrames: Integer;
      end;
    var
      FIdle: array of TIdleStack;
  public
    destructor Destroy; override;
    procedure Take(Capacity, MaximumFrames: Integer; out Stack: PJsValue; out Frames: PJsFrameArray);
    procedure Give(Capacity, MaximumFrames: Integer; Stack: PJsValue; Frames: PJsFrameArray);
  end;

  TJsInterpreterRealm = class(TJsRealm)
  private
    FStack: PJsValue;
    FStackCapacity: Integer;
    FStackTop: Integer;
    FFrames: PJsFrameArray;
    FMaximumFrames: Integer;
    FFrameCount: Integer;
    FRunDepth: Integer;
    { The frame index a call from another realm entered at (-1: none). }
    FForeignEntryFrame: Integer;
    FExit: TJsExitKind;
    function Run(StartThrowing: Boolean): TJsValue;
    function RunLoop(StartThrowing: Boolean): TJsValue;
    function ThrowPascalException(Fault: Exception): Boolean;
    function EnterFrame(Closure: TJsClosure; Base, ArgumentCount: Integer; NewTarget: TJsValue;
      Flags, ReturnRegister: Integer): Boolean;
    { A call in tail position (opTailCall) made in place of the frame:
      the callee, this and the arguments move down to the frame's own,
      and the callee's frame returns where this one would have. False
      (nothing done) when the frame must stay: a generator, async
      function, class constructor or a function not compiled yet is
      called, another realm's, or the frame constructs or is suspended. }
    function ReplaceFrameWithCall(Frame: PJsFrame; Closure: TJsClosure; CalleeRegister, Count: Integer): Boolean;
    function CallClosure(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer;
      NewTarget: TJsValue; IsConstruct: Boolean): TJsValue;
    function CallClosureOnStack(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer;
      NewTarget: TJsValue; IsConstruct: Boolean): TJsValue;
    function StartGenerator(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
    function GeneratorDefaultPrototype(Closure: TJsClosure): TJsObject;
    function StartGeneratorOnStack(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
    function StartAsync(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
    function StartAsyncOnStack(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
    { The register stack and frames are the runtime's while this realm
      runs (TJsStackPool): taken at the first entry, given back when it
      left the last frame. }
    procedure TakeStack;
    procedure ReleaseIdleStack;
    procedure SaveFrame(Suspension: TJsSuspension; Frame: PJsFrame; NextPC, SuspendPC, ResumeRegister: Integer);
    { Suspension waits for Value to settle (await). }
    function StartAwait(Suspension: TJsSuspension; const Value: TJsValue): Boolean;
    { yield* in an async generator: the instruction at PC (dst, iterator
      register pair), entered anew at each resumption. }
    function StepAsyncDelegate(FrameIndex, PC: Integer; out Yielded: TJsValue): TJsDelegateStep;
    function CreateArguments(Closure: TJsClosure; Args: PJsValue; Count: Integer): TJsObject;
    function Safepoint: Boolean;
    function Terminate(const Message: string): TJsValue;
    function FindHandler(Frame: PJsFrame; IsReturnCompletion: Boolean): Integer;
    { Property access with inline caches. }
    function GetNamedSlow(Base, Key: TJsValue; Cache: PJsPropertyCache): TJsValue;
    { A cache entry for Target's shape of a property found further up the
      chain than its prototype, still valid; nil when there is none. }
    function ChainEntryFor(Target: TJsObject; Cache: PJsPropertyCache): PJsPropertyCache;
    { Caches Key when it is found past Target's prototype, through
      cacheable prototypes only. }
    procedure FillChainEntry(Target: TJsObject; Key: TJsValue; Cache: PJsPropertyCache);
    function SetNamedSlow(Base, Key, Value: TJsValue; Cache: PJsPropertyCache; Strict: Boolean): Boolean;
    function DefineFieldSlow(Target: TJsObject; Key, Value: TJsValue; Cache: PJsPropertyCache): Boolean;
    function GetGlobal(Key: TJsValue; Cache: PJsPropertyCache; ForTypeof: Boolean): TJsValue;
    function SetGlobal(Key, Value: TJsValue; Cache: PJsPropertyCache; Strict: Boolean): Boolean;
    function DeclareGlobalVar(Key, Value: TJsValue; HasValue: Boolean; Flags: Integer): Boolean;
    function DeclareGlobalLexical(Key: TJsValue; IsConst: Boolean): Boolean;
    function DeleteGlobal(Key: TJsValue): TJsValue;
    { Classes and private names. }
    function MakeClass(Constructor_: TJsValue; Heritage: TJsValue; HasHeritage: Boolean;
      out Prototype: TJsObject): Boolean;
    function FindPrivate(Target: TJsValue; Name: TJsValue; out Holder: TJsObject; out Slot: Integer;
      out Flags: Byte): Boolean;
    function GetPrivate(Target, Name: TJsValue): TJsValue;
    function SetPrivate(Target, Name, Value: TJsValue): Boolean;
    function DefinePrivate(Target, Name, Value, Getter, Setter: TJsValue; IsAccessor: Boolean;
      Writable: Boolean = True): Boolean;
    function ForInStart(Value: TJsValue): TJsValue;
    function ForInNext(Iterator: TJsForInIterator; out Key: TJsValue): Integer;
    function SuperCall(Parent, NewTarget: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
    function NotCallable(Value: TJsValue): TJsValue;
    { Errors with made messages, apart from the hot functions that throw
      them (as ThrowNamingKey, Js.Conversions). }
    function ThrowUninitialized(Name: TJsValue): TJsValue;
    function ThrowClassConstructorCall(Code: TJsCode): TJsValue;
    { Bound function calls, apart from Call and Construct for the same
      reason (the merged argument list). }
    function CallBound(Bound: TJsBoundFunction; Args: PJsValue; Count: Integer): TJsValue;
    function ConstructBound(Bound: TJsBoundFunction; Args: PJsValue; Count: Integer; NewTarget: TJsValue): TJsValue;
    { The source text of the callee of the call the running frame is at
      ("a.b.c" of "a.b.c(x)"), '' when it is not a plain name or member
      chain. }
    function CurrentCalleeText: string;
    function TypedArrayLengthIntact(Target: TJsObject): Boolean; inline;
    function DynamicHas(Target: TJsObject; Key: TJsValue; Kind: Integer): Integer;
    function IsPlainTypedArrayIteration(Value: TJsValue): Boolean;
    { Another live realm (a function of it runs there). }
    function IsForeign(Realm: TJsRealm): Boolean; inline;
    { Calls F in Realm, noting this realm as its caller. }
    function ForeignCall(Realm: TJsRealm; F, This: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
    function ForeignConstruct(Realm: TJsRealm; F: TJsValue; Args: PJsValue; Count: Integer;
      NewTarget: TJsValue): TJsValue;
    { The realm whose errors [[Construct]] throws after a constructor's
      body: the caller's, when this frame was entered from another realm. }
    function ConstructErrorRealm(FrameIndex: Integer): TJsRealm;
  protected
    procedure TraceRealm(Tracer: TJsTracer); override;
  public
    FunctionShape: TJsShape;
    GlobalLexicals: TJsObject;
    GlobalEpoch: LongWord;
    MaximumRunDepth: Integer;
    { Unhandled rejections noted by the tracker. }
    UnhandledRejections: TJsValueList;
    { Rejected promises that got a handler after they left
      UnhandledRejections (HTML's rejectionhandled). }
    LateHandledRejections: TJsValueList;
    ConsoleWriter: TJsConsoleWriter;
    { The weak collections' state (Js.Builtins.Collections), freed with
      the realm. }
    WeakState: TObject;
    { The module loader (Js.Modules), freed with the realm. }
    ModuleLoader: TObject;
    { For console.time: milliseconds now (Js.Platform). }
    ConsoleIndent: Integer;
    { What a typed array's length getter is found through, as installed:
      the kinds' prototypes' shape, %TypedArray%.prototype's shape, the
      slot of its length accessor and the getter (TypedArrayLengthIntact
      lets the interpreter read the length directly while they hold). }
    TypedArrayKindShapes: array[TJsTypedArrayKind] of TJsShape;
    TypedArrayPrototypeShape: TJsShape;
    TypedArrayLengthSlot: Integer;
    TypedArrayLengthGetter: TJsValue;
    { %TypedArray%.prototype.values. }
    TypedArrayValues: TJsValue;
    constructor Create(ARuntime: TJsRuntime; StackCapacity: Integer = DefaultStackCapacity;
      MaximumFrames: Integer = DefaultMaximumFrames);
    destructor Destroy; override;
    function IsRunning: Boolean; override;
    function Call(F, This: TJsValue; Args: PJsValue; Count: Integer): TJsValue; override;
    function Construct(F: TJsValue; Args: PJsValue; Count: Integer; NewTarget: TJsValue): TJsValue; override;
    function NewError(Kind: TJsErrorKind; const Message: string): TJsObject; override;
    { The stack trace text of the frames running now. }
    function StackTraceText: string;
    { The frames' text, at most Error.stackTraceLimit of them, leaving
      out those down to the last call of SkipUntil (when not nil:
      Error.captureStackTrace's second argument). }
    function StackTraceTextFor(SkipUntil: TJsObject): string;
    { Error.stackTraceLimit (frames; -1 when it is not a number). }
    function StackTraceLimit: Integer;
    function NewClosure(Code: TJsCode; Environment: TJsEnvironment): TJsClosure;
    function RunScript(Code: TJsCode): TJsValue;
    { Resumes a generator or async function: the value it yields or
      returns, JsException; LastExitSuspended says which. }
    function ResumeSuspension(Suspension: TJsSuspension; Kind: Integer; Value: TJsValue): TJsValue;
    function ResumeSuspensionOnStack(Suspension: TJsSuspension; Kind: Integer; Value: TJsValue): TJsValue;
    function LastExitSuspended: Boolean; inline;
    property FrameCount: Integer read FFrameCount;
  end;

function ErrorKindName(Kind: TJsErrorKind): string;

var
  { Compiles a lazy function's code in place; False when that threw
  (set by Js.DirectEval, which has the compiler). }
  JsCompileLazyHook: function(R: TJsRealm; Code: TJsCode): Boolean = nil;
  { A direct eval: compiles Source (a string; Trusted: from an object
    HostGetCodeForEval took) against the scopes Chain describes and runs
    it in Environment (set by Js.DirectEval). }
  JsDirectEvalHook: function(R: TJsRealm; Source: TJsValue; Trusted: Boolean; Chain: TJsCell; Caller: TJsCode;
    Environment: TJsEnvironment; This: TJsValue): TJsValue = nil;
  { Called for each async generator made (Js.Generators sets up its
    driver). }
  JsAsyncGeneratorCreated: procedure(R: TJsRealm; Suspension: TJsSuspension) = nil;

implementation

uses
  Js.Disposal;

const
  ErrorNames: array[TJsErrorKind] of string = ('Error', 'EvalError', 'RangeError', 'ReferenceError',
    'SyntaxError', 'TypeError', 'URIError', 'AggregateError', 'SuppressedError', 'InternalError');
  ErrorPrototypeIntrinsics: array[TJsErrorKind] of TJsIntrinsic = (inErrorPrototype, inEvalErrorPrototype,
    inRangeErrorPrototype, inReferenceErrorPrototype, inSyntaxErrorPrototype, inTypeErrorPrototype,
    inUriErrorPrototype, inAggregateErrorPrototype, inSuppressedErrorPrototype, inInternalErrorPrototype);

function ErrorKindName(Kind: TJsErrorKind): string;
begin
  Result := ErrorNames[Kind];
end;

procedure TJsForInIterator.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkCell(Target);
  Tracer.MarkValues(@Keys[0], Length(Keys));
end;

function AsyncResume(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue; forward;

procedure TrackRejection(R: TJsRealm; Promise: TJsPromise; Handled: Boolean);
var
  Realm: TJsInterpreterRealm;
  Index, Count: Integer;
begin
  Realm := TJsInterpreterRealm(R);
  Count := Length(Realm.UnhandledRejections);
  if Handled then
  begin
    for Index := 0 to Count - 1 do
      if Realm.UnhandledRejections[Index] = JsObjectValue(Promise) then
      begin
        Realm.UnhandledRejections[Index] := Realm.UnhandledRejections[Count - 1];
        SetLength(Realm.UnhandledRejections, Count - 1);
        Exit;
      end;
    { Reported (or about to be) at an earlier checkpoint: the host may
      owe a rejectionhandled event. }
    Count := Length(Realm.LateHandledRejections);
    SetLength(Realm.LateHandledRejections, Count + 1);
    Realm.LateHandledRejections[Count] := JsObjectValue(Promise);
    Exit;
  end;
  SetLength(Realm.UnhandledRejections, Count + 1);
  Realm.UnhandledRejections[Count] := JsObjectValue(Promise);
end;

{ TJsStackPool }

const
  { Idle stacks kept for the next realm that runs. }
  IdleStacksKept = 4;

destructor TJsStackPool.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FIdle) do
  begin
    FreeMem(FIdle[Index].Stack);
    FreeMem(FIdle[Index].Frames);
  end;
  inherited Destroy;
end;

procedure TJsStackPool.Take(Capacity, MaximumFrames: Integer; out Stack: PJsValue; out Frames: PJsFrameArray);
var
  Index: Integer;
begin
  Index := High(FIdle);
  while Index >= 0 do
  begin
    if (FIdle[Index].Capacity = Capacity) and (FIdle[Index].MaximumFrames = MaximumFrames) then
    begin
      Stack := FIdle[Index].Stack;
      Frames := FIdle[Index].Frames;
      Delete(FIdle, Index, 1);
      Exit;
    end;
    Dec(Index);
  end;
  Stack := GetMem(Capacity * SizeOf(TJsValue));
  Frames := GetMem(MaximumFrames * SizeOf(TJsFrame));
end;

procedure TJsStackPool.Give(Capacity, MaximumFrames: Integer; Stack: PJsValue; Frames: PJsFrameArray);
begin
  if Length(FIdle) >= IdleStacksKept then
  begin
    FreeMem(Stack);
    FreeMem(Frames);
    Exit;
  end;
  SetLength(FIdle, Length(FIdle) + 1);
  FIdle[High(FIdle)].Stack := Stack;
  FIdle[High(FIdle)].Frames := Frames;
  FIdle[High(FIdle)].Capacity := Capacity;
  FIdle[High(FIdle)].MaximumFrames := MaximumFrames;
end;

function StackPoolOf(Runtime: TJsRuntime): TJsStackPool;
begin
  if Runtime.StackPool = nil then
    Runtime.StackPool := TJsStackPool.Create;
  Result := TJsStackPool(Runtime.StackPool);
end;

{ TJsInterpreterRealm }

constructor TJsInterpreterRealm.Create(ARuntime: TJsRuntime; StackCapacity: Integer; MaximumFrames: Integer);
begin
  inherited Create(ARuntime);
  TypedArrayLengthGetter := JsUndefined;
  TypedArrayValues := JsUndefined;
  FStackCapacity := StackCapacity;
  FMaximumFrames := MaximumFrames;
  FForeignEntryFrame := -1;
  MaximumRunDepth := DefaultMaximumRunDepth;
  FunctionShape := ShapeWithProperty(Heap, ARuntime.RootShape, LengthKey, PropertyConfigurable);
  FunctionShape := ShapeWithProperty(Heap, FunctionShape, ARuntime.AtomValue(anName), PropertyConfigurable);
  GlobalLexicals := NewObject(nil);
  JsRejectionTracker := @TrackRejection;
end;

destructor TJsInterpreterRealm.Destroy;
begin
  WeakState.Free;
  ModuleLoader.Free;
  if FStack <> nil then
    FreeMem(FStack);
  if FFrames <> nil then
    FreeMem(FFrames);
  inherited Destroy;
end;

procedure TJsInterpreterRealm.TraceRealm(Tracer: TJsTracer);
var
  Index: Integer;
  Kind: TJsTypedArrayKind;
  Frame: PJsFrame;
begin
  inherited TraceRealm(Tracer);
  if FStack <> nil then
    Tracer.MarkValues(FStack, FStackTop);
  for Index := 0 to FFrameCount - 1 do
  begin
    Frame := @FFrames^[Index];
    Tracer.MarkCell(Frame^.Code);
    Tracer.MarkCell(Frame^.Callee);
    Tracer.MarkCell(Frame^.Environment);
    Tracer.MarkValue(Frame^.NewTarget);
    Tracer.MarkCell(Frame^.Suspension);
  end;
  Tracer.MarkCell(FunctionShape);
  Tracer.MarkCell(GlobalLexicals);
  for Kind := Low(TJsTypedArrayKind) to High(TJsTypedArrayKind) do
    Tracer.MarkCell(TypedArrayKindShapes[Kind]);
  Tracer.MarkCell(TypedArrayPrototypeShape);
  Tracer.MarkValue(TypedArrayLengthGetter);
  Tracer.MarkValue(TypedArrayValues);
  Tracer.MarkValues(@UnhandledRejections[0], Length(UnhandledRejections));
  Tracer.MarkValues(@LateHandledRejections[0], Length(LateHandledRejections));
end;

function TJsInterpreterRealm.LastExitSuspended: Boolean;
begin
  Result := FExit = exSuspend;
end;

function TJsInterpreterRealm.NewClosure(Code: TJsCode; Environment: TJsEnvironment): TJsClosure;
var
  Prototype: TJsObject;
  Flags: LongWord;
begin
  Flags := Code.Flags;
  if (Flags and CodeGenerator) <> 0 then
  begin
    if (Flags and CodeAsync) <> 0 then
      Prototype := Intrinsics[inAsyncGeneratorFunctionPrototype]
    else
      Prototype := Intrinsics[inGeneratorFunctionPrototype];
  end
  else if (Flags and CodeAsync) <> 0 then
    Prototype := Intrinsics[inAsyncFunctionPrototype]
  else
    Prototype := Intrinsics[inFunctionPrototype];
  Result := TJsClosure.Create;
  Result.Realm := Self;
  Heap.Register(Result, ckObject);
  Result.Shape := FunctionShape;
  Result.Proto := Prototype;
  Result.ObjectClass := ocFunction;
  Result.ObjectFlags := ObjectExtensible or ObjectCallable;
  if (Flags and CodeConstructor) <> 0 then
  begin
    Result.ObjectFlags := Result.ObjectFlags or ObjectConstructor;
    if (Flags and CodeClassConstructor) = 0 then
      Result.ObjectFlags := Result.ObjectFlags or ObjectLazyPrototype;
  end
  else if (Flags and CodeGenerator) <> 0 then
    Result.ObjectFlags := Result.ObjectFlags or ObjectLazyPrototype;
  Result.InlineSlots[0] := JsInteger(Code.Length);
  if Code.Name <> nil then
    Result.InlineSlots[1] := JsStringValue(Code.Name)
  else
    Result.InlineSlots[1] := Runtime.AtomValue(anEmpty);
  Result.Code := Code;
  Result.Environment := Environment;
  Result.FieldInitializer := JsUndefined;
end;

function TJsInterpreterRealm.Terminate(const Message: string): TJsValue;
begin
  Runtime.Terminating := True;
  Result := Throw(JsObjectValue(NewError(ekInternal, Message)));
end;

function TJsInterpreterRealm.Safepoint: Boolean;
begin
  if Runtime.InterruptRequested then
  begin
    Runtime.InterruptRequested := False;
    Terminate('Script interrupted');
    Exit(False);
  end;
  if Heap.Sweeping then
    Heap.SweepSome;
  if Heap.ShouldCollect then
  begin
    Heap.Collect(True);
    if Heap.OverLimit then
    begin
      Terminate('Out of memory');
      Exit(False);
    end;
  end;
  Result := True;
end;

{ The length an array or typed array iterated by index has now. }
function FastIterationLength(Target: TJsObject): Int64; inline;
begin
  if Target.ObjectClass = ocTypedArray then
    Result := TJsTypedArray(Target).CurrentLength
  else
    Result := TJsArray(Target).ArrayLength;
end;

{ for-of over a typed array whose iteration nobody changed: iterated by
  index like a plain array. }
function TJsInterpreterRealm.IsPlainTypedArrayIteration(Value: TJsValue): Boolean;
var
  Target, KindPrototype, Prototype: TJsObject;
  Slot: Integer;
  Flags: Byte;
begin
  Result := False;
  if not JsIsObject(Value) then
    Exit;
  Target := JsAsObject(Value);
  if (Target.ObjectClass <> ocTypedArray) or TJsTypedArray(Target).IsOutOfBounds then
    Exit;
  KindPrototype := Target.Proto;
  if (Target.Shape <> Runtime.RootShape) or (KindPrototype = nil) or (KindPrototype.Shape <> TypedArrayKindShapes[TJsTypedArray(Target).ElementKind]) then
    Exit;
  Prototype := KindPrototype.Proto;
  if Prototype <> Intrinsics[inTypedArrayPrototype] then
    Exit;
  Slot := Prototype.Shape.Find(Runtime.SymbolValue(wsIterator), Flags);
  if (Slot < 0) or ((Flags and PropertyAccessor) <> 0) or (Prototype.GetSlot(Slot) <> TypedArrayValues) then
    Exit;
  Result := IsPlainArrayIterator(Self);
end;

function TJsInterpreterRealm.TypedArrayLengthIntact(Target: TJsObject): Boolean;
var
  KindPrototype, Prototype: TJsObject;
  Pair: TJsValue;
begin
  Result := False;
  KindPrototype := Target.Proto;
  if (Target.Shape <> Runtime.RootShape) or (KindPrototype = nil) or (KindPrototype.Shape <> TypedArrayKindShapes[TJsTypedArray(Target).ElementKind]) then
    Exit;
  Prototype := KindPrototype.Proto;
  if (Prototype <> Intrinsics[inTypedArrayPrototype]) or (Prototype.Shape <> TypedArrayPrototypeShape) then
    Exit;
  Pair := Prototype.GetSlot(TypedArrayLengthSlot);
  Result := TJsAccessorPair(JsAsCell(Pair)).Getter = TypedArrayLengthGetter;
end;

{ Whether a with object (Kind 0: @@unscopables can hide a name) or an
  eval var object (1) has the name; -1 when that threw. }
function TJsInterpreterRealm.DynamicHas(Target: TJsObject; Key: TJsValue; Kind: Integer): Integer;
var
  Unscopables, Blocked: TJsValue;
begin
  Result := Target.HasProperty(Self, Key);
  if (Result <= 0) or (Kind <> 0) then
    Exit;
  Unscopables := Target.Get(Self, Runtime.SymbolValue(wsUnscopables), JsObjectValue(Target));
  if Unscopables = JsException then
    Exit(-1);
  if not JsIsObject(Unscopables) then
    Exit;
  Blocked := JsAsObject(Unscopables).Get(Self, Key, Unscopables);
  if Blocked = JsException then
    Exit(-1);
  if ToBoolean(Blocked) then
    Result := 0;
end;

function TJsInterpreterRealm.NotCallable(Value: TJsValue): TJsValue;
var
  Callee: string;
begin
  Callee := CurrentCalleeText;
  if Callee = '' then
    Callee := ValueToPascal(Self, Value);
  Result := ThrowTypeError(Callee + ' is not a function');
end;

function TJsInterpreterRealm.ThrowUninitialized(Name: TJsValue): TJsValue;
begin
  Result := ThrowNamingKey(Self, ekReference, 'Cannot access ''', Name, ''' before initialization');
end;

function TJsInterpreterRealm.ThrowClassConstructorCall(Code: TJsCode): TJsValue;
begin
  Result := ThrowTypeError('Class constructor ' + StringToUtf8(Heap, Code.Name) + ' cannot be invoked without ''new''');
end;

function TJsInterpreterRealm.CurrentCalleeText: string;
const
  MaximumCalleeLength = 120;
var
  Frame: PJsFrame;
  Text: TJsSource;
  Line, Column, Offset, Start, Depth: Integer;
  Character: WideChar;
begin
  Result := '';
  if FFrameCount = 0 then
    Exit;
  Frame := @FFrames^[FFrameCount - 1];
  if (Frame^.Code = nil) or (Frame^.Code.Source = nil) or Frame^.Code.Source.Builtin then
    Exit;
  Line := Frame^.Code.LineAt(Frame^.PC, Column);
  if (Line <= 0) or (Column <= 0) then
    Exit;
  Text := Frame^.Code.Source;
  Offset := 1;
  while (Line > 1) and (Offset <= Text.Length) do
  begin
    if Text.UnitAt(Offset) = #10 then
      Dec(Line);
    Inc(Offset);
  end;
  Offset := Offset + Column - 1;
  Start := Offset;
  Depth := 0;
  while (Offset <= Text.Length) and (Offset - Start < MaximumCalleeLength) do
  begin
    Character := Text.UnitAt(Offset);
    if Depth > 0 then
    begin
      if Character = '[' then
        Inc(Depth)
      else if Character = ']' then
        Dec(Depth)
      else if (Character = #10) or (Character = '(') then
        Exit;
    end
    else if Character = '[' then
      Inc(Depth)
    else if not ((Character = '.') or (Character = '_') or (Character = '$') or (Character = '?') or
      ((Character >= 'a') and (Character <= 'z')) or ((Character >= 'A') and (Character <= 'Z')) or
      ((Character >= '0') and (Character <= '9'))) then
      Break;
    Inc(Offset);
  end;
  if (Offset > Text.Length) or (Offset = Start) or (Depth <> 0) then
    Exit;
  { The chain must end where the arguments begin. }
  Depth := Offset;
  while (Depth <= Text.Length) and ((Text.UnitAt(Depth) = ' ') or (Text.UnitAt(Depth) = #9)) do
    Inc(Depth);
  if (Depth > Text.Length) or (Text.UnitAt(Depth) <> '(') then
    Exit;
  Result := UTF8Encode(Text.Slice(Start, Offset - Start));
  if (Result <> '') and (Result[Length(Result)] in ['.', '?']) then
    Result := '';
end;

{ Errors }

function TJsInterpreterRealm.StackTraceLimit: Integer;
var
  ErrorConstructor: TJsObject;
  Slot: Integer;
  Flags: Byte;
  Value: TJsValue;
begin
  Result := 10;
  ErrorConstructor := Intrinsics[inError];
  if ErrorConstructor = nil then
    Exit;
  { Read without running code: a data property or nothing. }
  Slot := ErrorConstructor.Shape.Find(Intern('stackTraceLimit'), Flags);
  if (Slot < 0) or ((Flags and PropertyAccessor) <> 0) then
    Exit(-1);
  Value := ErrorConstructor.GetSlot(Slot);
  if not JsIsNumber(Value) then
    Exit(-1);
  if IsNaNDouble(JsNumberValue(Value)) or (JsNumberValue(Value) < 0) then
    Exit(0);
  if JsNumberValue(Value) > 1000 then
    Exit(1000);
  Result := Trunc(JsNumberValue(Value));
end;

function TJsInterpreterRealm.StackTraceText: string;
begin
  Result := StackTraceTextFor(nil);
end;

function TJsInterpreterRealm.StackTraceTextFor(SkipUntil: TJsObject): string;
var
  Index, Line, Column, Limit, Count, Top: Integer;
  Frame: PJsFrame;
  Name, FileName: string;
begin
  Result := '';
  Limit := StackTraceLimit;
  if Limit < 0 then
    Exit;
  Top := FFrameCount - 1;
  if SkipUntil <> nil then
  begin
    while (Top >= 0) and (FFrames^[Top].Callee <> SkipUntil) do
      Dec(Top);
    if Top < 0 then
      Exit;
    Dec(Top);
  end;
  Count := 0;
  for Index := Top downto 0 do
  begin
    if Count >= Limit then
      Break;
    Inc(Count);
    Frame := @FFrames^[Index];
    { Callers stand after their call instruction. }
    if Index < FFrameCount - 1 then
      Line := Frame^.Code.LineAt(Frame^.PC - 1, Column)
    else
      Line := Frame^.Code.LineAt(Frame^.PC, Column);
    Name := '';
    if Frame^.Code.Name <> nil then
      Name := StringToUtf8(Heap, Frame^.Code.Name);
    FileName := '';
    if Frame^.Code.Source <> nil then
      FileName := Frame^.Code.Source.FileName;
    if (Frame^.Code.Flags and CodeScript) <> 0 then
      Result := Result + #10'    at ' + FileName + ':' + IntToStr(Line) + ':' + IntToStr(Column)
    else
    begin
      if Name = '' then
        Name := '<anonymous>';
      Result := Result + #10'    at ' + Name + ' (' + FileName + ':' + IntToStr(Line) + ':' + IntToStr(Column) + ')';
    end;
    if Length(Result) > 4000 then
      Break;
  end;
end;

function TJsInterpreterRealm.NewError(Kind: TJsErrorKind; const Message: string): TJsObject;
var
  Header: string;
begin
  Result := NewObjectOfClass(TJsObject, Intrinsics[ErrorPrototypeIntrinsics[Kind]], ocError);
  if Message <> '' then
    Result.DefineData(Self, Atom(anMessage), NewString(Message), PropertyHidden);
  Header := ErrorNames[Kind];
  if Message <> '' then
    Header := Header + ': ' + Message;
  Result.DefineData(Self, Atom(anStack), NewString(Header + StackTraceText), PropertyHidden);
end;

{ Calls }

function TJsInterpreterRealm.CreateArguments(Closure: TJsClosure; Args: PJsValue; Count: Integer): TJsObject;
var
  Index: Integer;
  Thrower: TJsValue;
begin
  if (Closure.Code.Flags and CodeMappedArguments) <> 0 then
  begin
    { Mapped to the parameters by the prologue (opMapArguments). }
    Result := NewObjectOfClass(TJsMappedArguments, Intrinsics[inObjectPrototype], ocArguments);
    Result.ObjectFlags := Result.ObjectFlags or ObjectExotic;
  end
  else
    Result := NewObjectOfClass(TJsObject, Intrinsics[inObjectPrototype], ocArguments);
  if Count > 0 then
  begin
    Result.EnsureElementCapacity(Self, Count);
    for Index := 0 to Count - 1 do
      Result.Elements^[Index] := Args[Index];
    Result.ElementCount := Count;
  end;
  Result.DefineData(Self, LengthKey, JsInteger(Count), PropertyHidden);
  Result.DefineData(Self, Runtime.SymbolValue(wsIterator), JsObjectValue(Intrinsics[inArrayValues]), PropertyHidden);
  if (Closure.Code.Flags and CodeUnmappedArguments) <> 0 then
  begin
    Thrower := JsObjectValue(Intrinsics[inThrowTypeError]);
    Result.DefineAccessor(Self, Atom(anCallee), Thrower, Thrower, 0);
  end
  else
    Result.DefineData(Self, Atom(anCallee), JsObjectValue(Closure), PropertyHidden);
end;

function TJsInterpreterRealm.EnterFrame(Closure: TJsClosure; Base, ArgumentCount: Integer; NewTarget: TJsValue;
  Flags, ReturnRegister: Integer): Boolean;
var
  Code: TJsCode;
  Registers: PJsValue;
  Index, Start, Count: Integer;
  Rest: TJsArray;
  Arguments: TJsObject;
  This: TJsValue;
  Frame: PJsFrame;
begin
  Code := Closure.Code;
  if ((Code.Flags and CodeLazy) <> 0) and not JsCompileLazyHook(Self, Code) then
    Exit(False);
  if (FFrameCount >= FMaximumFrames) or (Base + Code.RegisterCount + 8 > FStackCapacity) then
  begin
    ThrowRangeError('Maximum call stack size exceeded');
    Exit(False);
  end;
  Registers := @FStack[Base];
  Rest := nil;
  Arguments := nil;
  if (Code.Flags and (CodeHasRest or CodeNeedsArguments)) <> 0 then
  begin
    if (Code.Flags and CodeHasRest) <> 0 then
    begin
      if ArgumentCount > Code.ParameterCount then
        Rest := NewArrayFrom(@Registers[Code.ParameterCount], ArgumentCount - Code.ParameterCount)
      else
        Rest := NewArray(0);
    end;
    if (Code.Flags and CodeNeedsArguments) <> 0 then
      Arguments := CreateArguments(Closure, Registers, ArgumentCount);
  end;
  Start := ArgumentCount;
  if Start > Code.ParameterCount then
    Start := Code.ParameterCount;
  Count := Code.RegisterCount;
  for Index := Start to Count - 1 do
    Registers[Index] := JsUndefined;
  if Rest <> nil then
    Registers[Code.RestRegister] := JsObjectValue(Rest);
  if Arguments <> nil then
    Registers[Code.ArgumentsRegister] := JsObjectValue(Arguments);
  if (Code.Flags and (CodeStrict or CodeArrow)) = 0 then
  begin
    This := Registers[-1];
    if JsIsNullish(This) then
      Registers[-1] := JsObjectValue(GlobalObject)
    else if not JsIsObject(This) then
      Registers[-1] := ToObject(Self, This);
  end;
  Frame := @FFrames^[FFrameCount];
  Frame^.Code := Code;
  Frame^.Callee := Closure;
  Frame^.Environment := Closure.Environment;
  Frame^.NewTarget := NewTarget;
  Frame^.Suspension := nil;
  Frame^.Base := Base;
  Frame^.PC := 0;
  Frame^.ReturnRegister := ReturnRegister;
  Frame^.ArgumentCount := ArgumentCount;
  Frame^.EnvironmentDepth := 0;
  Frame^.Flags := Flags;
  Frame^.SavedTop := FStackTop;
  FStackTop := Base + Count;
  Inc(FFrameCount);
  Result := True;
end;

function TJsInterpreterRealm.ReplaceFrameWithCall(Frame: PJsFrame; Closure: TJsClosure;
  CalleeRegister, Count: Integer): Boolean;
var
  Code: TJsCode;
  Base, ReturnRegister, Flags: Integer;
begin
  Result := False;
  Code := Closure.Code;
  if ((Code.Flags and (CodeGenerator or CodeAsync or CodeClassConstructor or CodeLazy)) <> 0) or
    IsForeign(Closure.Realm) or ((Frame^.Flags and FrameConstruct) <> 0) or (Frame^.Suspension <> nil) then
    Exit;
  Base := Frame^.Base;
  if Base + Count + Code.RegisterCount + 8 > FStackCapacity then
    Exit;
  Move(FStack[Base + CalleeRegister], FStack[Base - 2], (Count + 2) * SizeOf(TJsValue));
  ReturnRegister := Frame^.ReturnRegister;
  Flags := Frame^.Flags;
  FStackTop := Frame^.SavedTop;
  Dec(FFrameCount);
  Result := EnterFrame(Closure, Base, Count, JsUndefined, Flags, ReturnRegister);
end;

function TJsInterpreterRealm.CallClosure(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer;
  NewTarget: TJsValue; IsConstruct: Boolean): TJsValue;
begin
  if FStack = nil then
    TakeStack;
  Result := CallClosureOnStack(Closure, This, Args, Count, NewTarget, IsConstruct);
  ReleaseIdleStack;
end;

function TJsInterpreterRealm.StartGenerator(Closure: TJsClosure; This: TJsValue; Args: PJsValue;
  Count: Integer): TJsValue;
begin
  if FStack = nil then
    TakeStack;
  Result := StartGeneratorOnStack(Closure, This, Args, Count);
  ReleaseIdleStack;
end;

function TJsInterpreterRealm.StartAsync(Closure: TJsClosure; This: TJsValue; Args: PJsValue;
  Count: Integer): TJsValue;
begin
  if FStack = nil then
    TakeStack;
  Result := StartAsyncOnStack(Closure, This, Args, Count);
  ReleaseIdleStack;
end;

function TJsInterpreterRealm.ResumeSuspension(Suspension: TJsSuspension; Kind: Integer; Value: TJsValue): TJsValue;
begin
  if FStack = nil then
    TakeStack;
  Result := ResumeSuspensionOnStack(Suspension, Kind, Value);
  ReleaseIdleStack;
end;

procedure TJsInterpreterRealm.TakeStack;
begin
  StackPoolOf(Runtime).Take(FStackCapacity, FMaximumFrames, FStack, FFrames);
end;

procedure TJsInterpreterRealm.ReleaseIdleStack;
begin
  if (FStack = nil) or (FFrameCount > 0) or (FStackTop > 0) then
    Exit;
  if Runtime.StackPool <> nil then
    TJsStackPool(Runtime.StackPool).Give(FStackCapacity, FMaximumFrames, FStack, FFrames)
  else
  begin
    FreeMem(FStack);
    FreeMem(FFrames);
  end;
  FStack := nil;
  FFrames := nil;
end;

function TJsInterpreterRealm.CallClosureOnStack(Closure: TJsClosure; This: TJsValue; Args: PJsValue; Count: Integer;
  NewTarget: TJsValue; IsConstruct: Boolean): TJsValue;
var
  Code: TJsCode;
  Base, Index, Flags: Integer;
  Prototype: TJsObject;
begin
  Code := Closure.Code;
  if ((Code.Flags and CodeClassConstructor) <> 0) and not IsConstruct then
    Exit(ThrowClassConstructorCall(Code));
  if (Code.Flags and CodeGenerator) <> 0 then
    Exit(StartGenerator(Closure, This, Args, Count));
  if (Code.Flags and CodeAsync) <> 0 then
    Exit(StartAsync(Closure, This, Args, Count));
  if FRunDepth >= MaximumRunDepth then
    Exit(ThrowRangeError('Maximum call stack size exceeded'));
  Base := FStackTop + 2;
  if Base + Count + 8 > FStackCapacity then
    Exit(ThrowRangeError('Maximum call stack size exceeded'));
  FStack[Base - 2] := JsObjectValue(Closure);
  FStack[Base - 1] := This;
  for Index := 0 to Count - 1 do
    FStack[Base + Index] := Args[Index];
  Flags := FrameBase;
  if IsConstruct then
  begin
    Flags := Flags or FrameConstruct;
    if (Code.Flags and CodeDerivedConstructor) = 0 then
    begin
      { The new object, protected on the stack while the prototype is
        read (a getter could run). }
      FStackTop := Base + Count;
      Prototype := PrototypeFromConstructor(Self, NewTarget, inObjectPrototype);
      FStackTop := Base - 2;
      if Prototype = nil then
        Exit(JsException);
      FStack[Base - 1] := JsObjectValue(NewObject(Prototype));
    end
    else
      FStack[Base - 1] := JsUndefined;
  end;
  if not EnterFrame(Closure, Base, Count, NewTarget, Flags, -1) then
    Exit(JsException);
  Result := Run(False);
end;

{ The prototype of a generator object whose function's prototype
  property is no object: the intrinsic of the function's realm. }
function TJsInterpreterRealm.GeneratorDefaultPrototype(Closure: TJsClosure): TJsObject;
var
  Realm: TJsRealm;
begin
  Realm := Closure.Realm;
  if Realm = nil then
    Realm := Self;
  if (Closure.Code.Flags and CodeAsync) <> 0 then
    Result := Realm.Intrinsics[inAsyncGeneratorPrototype]
  else
    Result := Realm.Intrinsics[inGeneratorPrototype];
end;

function TJsInterpreterRealm.StartGeneratorOnStack(Closure: TJsClosure; This: TJsValue; Args: PJsValue;
  Count: Integer): TJsValue;
var
  Suspension: TJsSuspension;
  Base, Index: Integer;
  Prototype: TJsObject;
  Mark: Integer;
begin
  { The prototype property is read once the parameters are bound (at
    opInitialYield); until then the default of the function's realm. }
  Prototype := GeneratorDefaultPrototype(Closure);
  if (Closure.Code.Flags and CodeAsync) <> 0 then
    Suspension := TJsSuspension(NewObjectOfClass(TJsSuspension, Prototype, ocAsyncGenerator))
  else
    Suspension := TJsSuspension(NewObjectOfClass(TJsSuspension, Prototype, ocGenerator));
  Suspension.IsAsyncGenerator := (Closure.Code.Flags and CodeAsync) <> 0;
  Suspension.Promise := JsUndefined;
  Suspension.ResolveFunction := JsUndefined;
  Suspension.RejectFunction := JsUndefined;
  Suspension.Queue := JsUndefined;
  Suspension.Callee := JsObjectValue(Closure);
  Suspension.NewTarget := JsUndefined;
  Suspension.ThisValue := JsUndefined;
  Suspension.ResumeRegister := -1;
  Mark := Runtime.PushRoot(JsObjectValue(Suspension));
  try
    if Suspension.IsAsyncGenerator and Assigned(JsAsyncGeneratorCreated) then
      JsAsyncGeneratorCreated(Self, Suspension);
    Base := FStackTop + 2;
    if Base + Count + 8 > FStackCapacity then
      Exit(ThrowRangeError('Maximum call stack size exceeded'));
    FStack[Base - 2] := JsObjectValue(Closure);
    FStack[Base - 1] := This;
    for Index := 0 to Count - 1 do
      FStack[Base + Index] := Args[Index];
    if not EnterFrame(Closure, Base, Count, JsUndefined, FrameBase, -1) then
      Exit(JsException);
    FFrames^[FFrameCount - 1].Suspension := Suspension;
    Result := Run(False);
    if Result = JsException then
      Exit;
    Result := JsObjectValue(Suspension);
  finally
    Runtime.PopRoots(Mark);
  end;
end;

function TJsInterpreterRealm.StartAsyncOnStack(Closure: TJsClosure; This: TJsValue; Args: PJsValue;
  Count: Integer): TJsValue;
var
  Suspension: TJsSuspension;
  Promise: TJsPromise;
  Base, Index, Mark: Integer;
  Outcome, Reason: TJsValue;
begin
  Promise := NewPromise(Self);
  Suspension := TJsSuspension(NewObjectOfClass(TJsSuspension, nil, ocObject));
  Suspension.Promise := JsObjectValue(Promise);
  Suspension.ResolveFunction := JsUndefined;
  Suspension.RejectFunction := JsUndefined;
  Suspension.Queue := JsUndefined;
  Suspension.Callee := JsObjectValue(Closure);
  Suspension.NewTarget := JsUndefined;
  Suspension.ThisValue := JsUndefined;
  Suspension.ResumeRegister := -1;
  Mark := Runtime.PushRoot(JsObjectValue(Suspension));
  try
    Base := FStackTop + 2;
    if Base + Count + 8 > FStackCapacity then
      Exit(ThrowRangeError('Maximum call stack size exceeded'));
    FStack[Base - 2] := JsObjectValue(Closure);
    FStack[Base - 1] := This;
    for Index := 0 to Count - 1 do
      FStack[Base + Index] := Args[Index];
    if not EnterFrame(Closure, Base, Count, JsUndefined, FrameBase, -1) then
    begin
      Reason := Runtime.TakeException;
      RejectPromise(Self, Promise, Reason);
      Exit(JsObjectValue(Promise));
    end;
    FFrames^[FFrameCount - 1].Suspension := Suspension;
    Suspension.State := ssExecuting;
    Outcome := Run(False);
    if Outcome = JsException then
    begin
      if Runtime.Terminating then
        Exit(JsException);
      Reason := Runtime.TakeException;
      Suspension.State := ssCompleted;
      RejectPromise(Self, Promise, Reason);
    end
    else if FExit = exReturn then
    begin
      Suspension.State := ssCompleted;
      ResolvePromise(Self, Promise, Outcome);
    end;
    Result := JsObjectValue(Promise);
  finally
    Runtime.PopRoots(Mark);
  end;
end;

procedure TJsInterpreterRealm.SaveFrame(Suspension: TJsSuspension; Frame: PJsFrame; NextPC, SuspendPC,
  ResumeRegister: Integer);
var
  Count: Integer;
  Registers: PJsValue;
begin
  Count := Frame^.Code.RegisterCount;
  Registers := @FStack[Frame^.Base];
  if Length(Suspension.Registers) <> Count then
    SetLength(Suspension.Registers, Count);
  if Count > 0 then
    Move(Registers^, Suspension.Registers[0], Count * SizeOf(TJsValue));
  Suspension.Code := Frame^.Code;
  Suspension.Callee := Registers[-2];
  Suspension.ThisValue := Registers[-1];
  Suspension.NewTarget := Frame^.NewTarget;
  Suspension.PC := NextPC;
  Suspension.SuspendPC := SuspendPC;
  Suspension.ResumeRegister := ResumeRegister;
  Suspension.Environment := Frame^.Environment;
  Suspension.EnvironmentDepth := Frame^.EnvironmentDepth;
  Suspension.ArgumentCount := Frame^.ArgumentCount;
end;

function TJsInterpreterRealm.StartAwait(Suspension: TJsSuspension; const Value: TJsValue): Boolean;
var
  Promise: TJsPromise;
  OnFulfilled, OnRejected: TJsNativeFunction;
begin
  Promise := PromiseResolveIntrinsic(Self, Value);
  if Promise = nil then
    Exit(False);
  OnFulfilled := NewNativeFunctionWithKey(Self, Atom(anEmpty), @AsyncResume, 1, ResumeNext);
  OnFulfilled.Data := JsObjectValue(Suspension);
  OnRejected := NewNativeFunctionWithKey(Self, Atom(anEmpty), @AsyncResume, 1, ResumeThrow);
  OnRejected.Data := JsObjectValue(Suspension);
  if Suspension.IsAsyncGenerator then
  begin
    OnFulfilled.Data2 := Suspension.ResolveFunction;
    OnRejected.Data2 := Suspension.RejectFunction;
  end;
  PerformPromiseThen(Self, Promise, JsObjectValue(OnFulfilled), JsObjectValue(OnRejected), JsUndefined,
    JsUndefined, JsUndefined);
  Result := True;
end;

{ YieldExpression : yield * AssignmentExpression, for an async
  generator (ECMA-262 15.5.5): each call of the inner iterator is
  awaited, so is a value the generator returns with. The instruction
  runs again at each resumption (a yield or an await of its own); the
  suspension remembers what it waits for. }
function TJsInterpreterRealm.StepAsyncDelegate(FrameIndex, PC: Integer; out Yielded: TJsValue): TJsDelegateStep;
var
  Frame: PJsFrame;
  Suspension: TJsSuspension;
  Regs: PJsValue;
  Target, Index, Kind, Waited: Integer;
  Received, Outcome, Method, Value: TJsValue;
  Completion: TJsReturnCompletion;

  function Await(const Awaited: TJsValue; What: Integer): TJsDelegateStep;
  begin
    if not StartAwait(Suspension, Awaited) then
      Exit(dsException);
    Frame := @FFrames^[FrameIndex];
    Suspension.DelegateAwait := What;
    SaveFrame(Suspension, Frame, PC, PC, Target);
    Suspension.Delegating := True;
    Suspension.Awaiting := True;
    Result := dsAwait;
  end;

  function ReturnWith(const Returned: TJsValue): TJsDelegateStep;
  begin
    Completion := TJsReturnCompletion.Create;
    Heap.Register(Completion, ckOther);
    Completion.Value := Returned;
    Throw(JsCellValue(JsObjectBase, Completion));
    Result := dsException;
  end;

begin
  Yielded := JsUndefined;
  Frame := @FFrames^[FrameIndex];
  Suspension := Frame^.Suspension;
  Regs := @FStack[Frame^.Base];
  Target := Frame^.Code.Instructions[PC + 1];
  Index := Frame^.Code.Instructions[PC + 2];
  Received := Regs[Target];
  Kind := Suspension.ResumeKind;
  Suspension.ResumeKind := ResumeNext;
  Waited := Suspension.DelegateAwait;
  Suspension.DelegateAwait := DelegateAwaitNone;
  { A rejected await throws here, but for the received value (it is
    thrown into the inner iterator). }
  if (Kind = ResumeThrow) and (Waited in [DelegateAwaitResult, DelegateAwaitReturn, DelegateAwaitClose]) then
  begin
    Throw(Received);
    Exit(dsException);
  end;
  case Waited of
    DelegateAwaitResult:
      begin
        Kind := Suspension.DelegateKind;
        Outcome := Received;
      end;
    DelegateAwaitReturnValue:
      if Kind <> ResumeThrow then
        Kind := ResumeReturn;
    DelegateAwaitReturn:
      Exit(ReturnWith(Received));
    DelegateAwaitClose:
      begin
        if not JsIsObject(Received) then
          ThrowTypeError('Iterator result ' + ValueToPascal(Self, Received) + ' is not an object')
        else
          ThrowTypeError('The iterator does not provide a ''throw'' method');
        Exit(dsException);
      end;
  else
    { A return resumption: its value is awaited first. }
    if Kind = ResumeReturn then
      Exit(Await(Received, DelegateAwaitReturnValue));
  end;
  if Waited <> DelegateAwaitResult then
  begin
    case Kind of
      ResumeNext:
        Outcome := Call(Regs[Index + 1], Regs[Index], @Received, 1);
      ResumeThrow:
        begin
          Method := GetMethod(Self, Regs[Index], Atom(anThrow));
          if Method = JsException then
            Exit(dsException);
          if Method = JsUndefined then
          begin
            { Close the iterator, then complain. }
            Method := GetMethod(Self, Regs[Index], Atom(anReturn));
            if Method = JsException then
              Exit(dsException);
            if Method = JsUndefined then
            begin
              ThrowTypeError('The iterator does not provide a ''throw'' method');
              Exit(dsException);
            end;
            Outcome := Call(Method, Regs[Index], nil, 0);
            if Outcome = JsException then
              Exit(dsException);
            Exit(Await(Outcome, DelegateAwaitClose));
          end;
          Outcome := Call(Method, Regs[Index], @Received, 1);
        end;
    else
      Method := GetMethod(Self, Regs[Index], Atom(anReturn));
      if Method = JsException then
        Exit(dsException);
      if Method = JsUndefined then
        Exit(Await(Received, DelegateAwaitReturn));
      Outcome := Call(Method, Regs[Index], @Received, 1);
    end;
    if Outcome = JsException then
      Exit(dsException);
    Suspension.DelegateKind := Kind;
    Exit(Await(Outcome, DelegateAwaitResult));
  end;
  if not JsIsObject(Outcome) then
  begin
    ThrowTypeError('Iterator result ' + ValueToPascal(Self, Outcome) + ' is not an object');
    Exit(dsException);
  end;
  Value := JsAsObject(Outcome).GetValue(Self, Atom(anDone));
  if Value = JsException then
    Exit(dsException);
  if ToBoolean(Value) then
  begin
    Value := JsAsObject(Outcome).GetValue(Self, Atom(anValue));
    if Value = JsException then
      Exit(dsException);
    if Kind = ResumeReturn then
      Exit(Await(Value, DelegateAwaitReturn));
    Frame := @FFrames^[FrameIndex];
    FStack[Frame^.Base + Target] := Value;
    Exit(dsDone);
  end;
  Yielded := JsAsObject(Outcome).GetValue(Self, Atom(anValue));
  if Yielded = JsException then
    Exit(dsException);
  Frame := @FFrames^[FrameIndex];
  SaveFrame(Suspension, Frame, PC, PC, Target);
  Suspension.Delegating := True;
  Result := dsYield;
end;

function TJsInterpreterRealm.ResumeSuspensionOnStack(Suspension: TJsSuspension; Kind: Integer;
  Value: TJsValue): TJsValue;
var
  Base, Count: Integer;
  Frame: PJsFrame;
  Completion: TJsReturnCompletion;
  Throwing: Boolean;
begin
  if FRunDepth >= MaximumRunDepth then
    Exit(ThrowRangeError('Maximum call stack size exceeded'));
  Count := Suspension.Code.RegisterCount;
  Base := FStackTop + 2;
  if (FFrameCount >= FMaximumFrames) or (Base + Count + 8 > FStackCapacity) then
    Exit(ThrowRangeError('Maximum call stack size exceeded'));
  FStack[Base - 2] := Suspension.Callee;
  FStack[Base - 1] := Suspension.ThisValue;
  if Count > 0 then
    Move(Suspension.Registers[0], FStack[Base], Count * SizeOf(TJsValue));
  Frame := @FFrames^[FFrameCount];
  Frame^.Code := Suspension.Code;
  Frame^.Callee := JsAsObject(Suspension.Callee);
  Frame^.Environment := Suspension.Environment;
  Frame^.NewTarget := Suspension.NewTarget;
  Frame^.Suspension := Suspension;
  Frame^.Base := Base;
  Frame^.PC := Suspension.PC;
  Frame^.ReturnRegister := -1;
  Frame^.ArgumentCount := Suspension.ArgumentCount;
  Frame^.EnvironmentDepth := Suspension.EnvironmentDepth;
  Frame^.Flags := FrameBase;
  Frame^.SavedTop := FStackTop;
  FStackTop := Base + Count;
  Inc(FFrameCount);
  Suspension.State := ssExecuting;
  Suspension.Awaiting := False;
  Throwing := False;
  if Suspension.Delegating then
  begin
    Suspension.Delegating := False;
    Suspension.ResumeKind := Kind;
    FStack[Base + Suspension.ResumeRegister] := Value;
    Frame^.PC := Suspension.SuspendPC;
  end
  else
    case Kind of
      ResumeNext:
        if Suspension.ResumeRegister >= 0 then
          FStack[Base + Suspension.ResumeRegister] := Value;
      ResumeThrow:
        begin
          Throw(Value);
          Frame^.PC := Suspension.SuspendPC;
          Throwing := True;
        end;
    else
      Completion := TJsReturnCompletion.Create;
      Heap.Register(Completion, ckOther);
      Completion.Value := Value;
      Throw(JsCellValue(JsObjectBase, Completion));
      Frame^.PC := Suspension.SuspendPC;
      Throwing := True;
    end;
  Result := Run(Throwing);
  if (Result = JsException) or (FExit = exReturn) then
    Suspension.State := ssCompleted;
end;

function TJsInterpreterRealm.IsForeign(Realm: TJsRealm): Boolean;
begin
  Result := (Realm <> Self) and (Realm <> nil) and not Realm.Detached;
end;

function TJsInterpreterRealm.ForeignCall(Realm: TJsRealm; F, This: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
var
  Saved: TJsRealm;
  SavedEntry: Integer;
begin
  Saved := Realm.CallerRealm;
  SavedEntry := TJsInterpreterRealm(Realm).FForeignEntryFrame;
  Realm.CallerRealm := Self;
  TJsInterpreterRealm(Realm).FForeignEntryFrame := TJsInterpreterRealm(Realm).FFrameCount;
  try
    Result := Realm.Call(F, This, Args, Count);
  finally
    Realm.CallerRealm := Saved;
    TJsInterpreterRealm(Realm).FForeignEntryFrame := SavedEntry;
  end;
end;

function TJsInterpreterRealm.ForeignConstruct(Realm: TJsRealm; F: TJsValue; Args: PJsValue; Count: Integer;
  NewTarget: TJsValue): TJsValue;
var
  Saved: TJsRealm;
  SavedEntry: Integer;
begin
  Saved := Realm.CallerRealm;
  SavedEntry := TJsInterpreterRealm(Realm).FForeignEntryFrame;
  Realm.CallerRealm := Self;
  TJsInterpreterRealm(Realm).FForeignEntryFrame := TJsInterpreterRealm(Realm).FFrameCount;
  try
    Result := Realm.Construct(F, Args, Count, NewTarget);
  finally
    Realm.CallerRealm := Saved;
    TJsInterpreterRealm(Realm).FForeignEntryFrame := SavedEntry;
  end;
end;

function TJsInterpreterRealm.ConstructErrorRealm(FrameIndex: Integer): TJsRealm;
begin
  Result := Self;
  if (FrameIndex = FForeignEntryFrame) and (CallerRealm <> nil) and not CallerRealm.Detached then
    Result := CallerRealm;
end;

function TJsInterpreterRealm.IsRunning: Boolean;
begin
  Result := (FFrameCount > 0) or (FRunDepth > 0);
end;

{ Native callbacks return JsException rather than raise (Js.Engine), so
  the run depth needs no exception frame to be put back, here as in the
  interpreter's own call instruction. }
function TJsInterpreterRealm.Call(F, This: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
var
  Target: TJsObject;
  Native: TJsNativeFunction;
begin
  if not CanEnter then
    Exit(RefuseEntry);
  if not JsIsObject(F) then
    Exit(NotCallable(F));
  Target := JsAsObject(F);
  if IsClosure(Target) then
  begin
    if IsForeign(TJsClosure(Target).Realm) then
      Exit(ForeignCall(TJsClosure(Target).Realm, F, This, Args, Count));
    Exit(CallClosure(TJsClosure(Target), This, Args, Count, JsUndefined, False));
  end;
  if IsNativeFunction(Target) then
  begin
    Native := TJsNativeFunction(Target);
    if IsForeign(Native.Realm) then
      Exit(ForeignCall(Native.Realm, F, This, Args, Count));
    if FRunDepth >= MaximumRunDepth then
      Exit(ThrowRangeError('Maximum call stack size exceeded'));
    Inc(FRunDepth);
    if Assigned(Native.Callback) then
      Result := Native.Callback(Self, This, PJsValueArray(Args), Count, Native, JsUndefined)
    else
      Result := Native.Method(Self, This, PJsValueArray(Args), Count, Native, JsUndefined);
    Dec(FRunDepth);
    Exit;
  end;
  if Target is TJsBoundFunction then
    Exit(CallBound(TJsBoundFunction(Target), Args, Count));
  if Target.IsCallable then
    Exit(Target.CallAsFunction(Self, This, Args, Count));
  Result := NotCallable(F);
end;

function TJsInterpreterRealm.CallBound(Bound: TJsBoundFunction; Args: PJsValue; Count: Integer): TJsValue;
var
  Merged: TJsValueList;
  Index, BoundCount: Integer;
begin
  BoundCount := Length(Bound.BoundArguments);
  if BoundCount = 0 then
    Exit(Call(Bound.Target, Bound.BoundThis, Args, Count));
  Merged := nil;
  SetLength(Merged, BoundCount + Count);
  for Index := 0 to BoundCount - 1 do
    Merged[Index] := Bound.BoundArguments[Index];
  for Index := 0 to Count - 1 do
    Merged[BoundCount + Index] := Args[Index];
  Result := Call(Bound.Target, Bound.BoundThis, @Merged[0], Length(Merged));
end;

function TJsInterpreterRealm.Construct(F: TJsValue; Args: PJsValue; Count: Integer; NewTarget: TJsValue): TJsValue;
var
  Target: TJsObject;
  Native: TJsNativeFunction;
begin
  if not CanEnter then
    Exit(RefuseEntry);
  if not JsIsConstructor(F) then
    Exit(ThrowNamingValue(Self, ekType, '', F, ' is not a constructor'));
  Target := JsAsObject(F);
  if IsClosure(Target) then
  begin
    if IsForeign(TJsClosure(Target).Realm) then
      Exit(ForeignConstruct(TJsClosure(Target).Realm, F, Args, Count, NewTarget));
    Exit(CallClosure(TJsClosure(Target), JsUndefined, Args, Count, NewTarget, True));
  end;
  if IsNativeFunction(Target) then
  begin
    Native := TJsNativeFunction(Target);
    if IsForeign(Native.Realm) then
      Exit(Native.Realm.Construct(F, Args, Count, NewTarget));
    if FRunDepth >= MaximumRunDepth then
      Exit(ThrowRangeError('Maximum call stack size exceeded'));
    Inc(FRunDepth);
    if Assigned(Native.Callback) then
      Result := Native.Callback(Self, JsUndefined, PJsValueArray(Args), Count, Native, NewTarget)
    else
      Result := Native.Method(Self, JsUndefined, PJsValueArray(Args), Count, Native, NewTarget);
    Dec(FRunDepth);
    Exit;
  end;
  if Target is TJsBoundFunction then
  begin
    if NewTarget = F then
      NewTarget := TJsBoundFunction(Target).Target;
    Exit(ConstructBound(TJsBoundFunction(Target), Args, Count, NewTarget));
  end;
  Result := Target.ConstructAsFunction(Self, Args, Count, NewTarget);
end;

function TJsInterpreterRealm.ConstructBound(Bound: TJsBoundFunction; Args: PJsValue; Count: Integer;
  NewTarget: TJsValue): TJsValue;
var
  Merged: TJsValueList;
  Index, BoundCount: Integer;
begin
  BoundCount := Length(Bound.BoundArguments);
  Merged := nil;
  SetLength(Merged, BoundCount + Count + 1);
  for Index := 0 to BoundCount - 1 do
    Merged[Index] := Bound.BoundArguments[Index];
  for Index := 0 to Count - 1 do
    Merged[BoundCount + Index] := Args[Index];
  Result := Construct(Bound.Target, @Merged[0], BoundCount + Count, NewTarget);
end;

function TJsInterpreterRealm.RunScript(Code: TJsCode): TJsValue;
var
  Script: TJsClosure;
  Mark: Integer;
begin
  if not CanEnter then
    Exit(RefuseEntry);
  Script := NewClosure(Code, nil);
  Mark := Runtime.PushRoot(JsObjectValue(Script));
  try
    Result := CallClosure(Script, JsObjectValue(GlobalObject), nil, 0, JsUndefined, False);
  finally
    Runtime.PopRoots(Mark);
  end;
end;

function TJsInterpreterRealm.SuperCall(Parent, NewTarget: TJsValue; Args: PJsValue; Count: Integer): TJsValue;
begin
  if not JsIsConstructor(Parent) then
    Exit(ThrowTypeError('Super constructor is not a constructor'));
  Result := Construct(Parent, Args, Count, NewTarget);
end;

{ Property access }

{ Whether an object of the chain can be cached through: an ordinary
  prototype whose changes bump the prototype shape epoch. }
function IsCacheablePrototype(Target: TJsObject): Boolean; inline;
begin
  Result := (Target.ObjectFlags and (ObjectExotic or ObjectLazyPrototype or ObjectIsPrototype)) = ObjectIsPrototype;
end;

function TJsInterpreterRealm.ChainEntryFor(Target: TJsObject; Cache: PJsPropertyCache): PJsPropertyCache;
var
  Walk: TJsObject;
  Steps: Integer;
begin
  if Cache^.Shape = Target.Shape then
    Result := Cache
  else if Cache^.Extra <> nil then
    Result := FindCacheEntry(Cache, Target.Shape)
  else
    Exit(nil);
  if (Result = nil) or (Result^.Prototype = nil) or (Result^.Prototype <> Target.Proto) or
    (Result^.Epoch <> Runtime.PrototypeShapeEpoch) or (Result^.Generation <> Target.Shape.Generation) or
    (Result^.Holder.Shape <> Result^.NewShape) then
    Exit(nil);
  { The links themselves, as some are made directly at setup. }
  Walk := Result^.Prototype;
  for Steps := 2 to Result^.Depth do
  begin
    Walk := Walk.Proto;
    if Walk = nil then
      Exit(nil);
  end;
  if (Walk <> Result^.Holder) or (Result^.Slot < 0) and (Walk.Proto <> nil) then
    Result := nil;
end;

procedure TJsInterpreterRealm.FillChainEntry(Target: TJsObject; Key: TJsValue; Cache: PJsPropertyCache);
var
  Holder, Last: TJsObject;
  Depth, Slot: Integer;
  Flags: Byte;
begin
  Holder := Target.Proto;
  if (Holder = nil) or not IsCacheablePrototype(Holder) or (Key = LengthKey) and (Holder.ObjectClass = ocArray) then
    Exit;
  Holder.PrepareKey(Self, Key);
  Slot := Holder.Shape.Find(Key, Flags);
  { A data property of the prototype has the interpreter's own entry. }
  if (Slot >= 0) and ((Flags and PropertyAccessor) = 0) then
    Exit;
  Depth := 1;
  Last := Holder;
  while Slot < 0 do
  begin
    Holder := Holder.Proto;
    if Holder = nil then
      Break;
    Inc(Depth);
    if (Depth > High(Byte)) or not IsCacheablePrototype(Holder) or (Key = LengthKey) and
      (Holder.ObjectClass = ocArray) then
      Exit;
    { Every object a cached lookup passes has made Key's lazy member, so
      making one later never hides an entry (Js.LazyMembers). }
    Holder.PrepareKey(Self, Key);
    Slot := Holder.Shape.Find(Key, Flags);
    Last := Holder;
  end;
  if Slot < 0 then
  begin
    { Nowhere on the chain: an absent entry, held by the chain's last
      object (whose prototype must stay null). Any property added to an
      object of the chain moves the prototype shape epoch. }
    Holder := Last;
    Flags := 0;
  end;
  Cache := CacheEntryFor(Cache, Target.Shape);
  Cache^.Shape := Target.Shape;
  Cache^.Generation := Target.Shape.Generation;
  Cache^.Slot := Slot;
  Cache^.Holder := Holder;
  { Kept apart from HolderShape, which stays nil so that the interpreter's
    own prototype check never takes this entry (a receiver of the same
    shape whose prototype is the holder would read an accessor's slot). }
  Cache^.HolderShape := nil;
  Cache^.NewShape := Holder.Shape;
  Cache^.Epoch := Runtime.PrototypeShapeEpoch;
  Cache^.Depth := Depth;
  Cache^.HolderAccessor := (Flags and PropertyAccessor) <> 0;
  Cache^.Prototype := Target.Proto;
end;

function TJsInterpreterRealm.GetNamedSlow(Base, Key: TJsValue; Cache: PJsPropertyCache): TJsValue;
var
  Target, Holder: TJsObject;
  Entry: PJsPropertyCache;
  Pair: TJsAccessorPair;
  Slot: Integer;
  Flags: Byte;
begin
  if JsIsObject(Base) then
  begin
    Target := JsAsObject(Base);
    { An array's length is no property of its shape (nor its
      prototype's, Array.prototype being an array). }
    if ((Target.ObjectFlags and (ObjectExotic or ObjectLazyPrototype)) = 0) and
      ((Key <> LengthKey) or (Target.ObjectClass <> ocArray)) then
    begin
      { Found further up the chain before (the interpreter's own check
        covers the receiver and its prototype). }
      Entry := ChainEntryFor(Target, Cache);
      if Entry <> nil then
      begin
        { Absent from the whole chain. }
        if Entry^.Slot < 0 then
          Exit(JsUndefined);
        Result := Entry^.Holder.GetSlot(Entry^.Slot);
        if not Entry^.HolderAccessor then
          Exit;
        Pair := TJsAccessorPair(JsAsCell(Result));
        if Pair.Getter = JsUndefined then
          Exit(JsUndefined);
        Exit(Call(Pair.Getter, Base, nil, 0));
      end;
      Target.PrepareKey(Self, Key);
      Slot := Target.Shape.Find(Key, Flags);
      if Slot >= 0 then
      begin
        if (Flags and PropertyAccessor) = 0 then
        begin
          Cache := CacheEntryFor(Cache, Target.Shape);
          Cache^.Shape := Target.Shape;
          Cache^.Generation := Target.Shape.Generation;
          Cache^.Slot := Slot;
          Cache^.Holder := nil;
          Cache^.Prototype := nil;
          Exit(Target.GetSlot(Slot));
        end;
      end
      else if not Target.Shape.IsDictionary then
      begin
        Holder := Target.Proto;
        if (Holder <> nil) and ((Holder.ObjectFlags and (ObjectExotic or ObjectLazyPrototype)) = 0) and
          not Holder.Shape.IsDictionary and (Target.ObjectClass <> ocArray) and
          ((Key <> LengthKey) or (Holder.ObjectClass <> ocArray)) or
          ((Holder <> nil) and (Target.ObjectClass = ocArray) and not JsIsInteger(Key) and
          ((Holder.ObjectFlags and (ObjectExotic or ObjectLazyPrototype)) = 0) and not Holder.Shape.IsDictionary) then
        begin
          Holder.PrepareKey(Self, Key);
          Slot := Holder.Shape.Find(Key, Flags);
          if (Slot >= 0) and ((Flags and PropertyAccessor) = 0) then
          begin
            Cache := CacheEntryFor(Cache, Target.Shape);
            Cache^.Shape := Target.Shape;
            Cache^.Generation := Target.Shape.Generation;
            Cache^.Slot := Slot;
            Cache^.Holder := Holder;
            Cache^.HolderShape := Holder.Shape;
            Cache^.Prototype := nil;
            Exit(Holder.GetSlot(Slot));
          end;
          if not JsIsInteger(Key) and ((Slot < 0) or ((Flags and PropertyAccessor) <> 0)) then
            FillChainEntry(Target, Key, Cache);
        end;
      end;
    end;
    Exit(Target.Get(Self, Key, Base));
  end;
  { A method of a primitive string: String.prototype's own data
    property, cached as for that object (a site reading it of
    String.prototype itself reads the same slot). }
  if JsIsString(Base) and not JsIsInteger(Key) and (Key <> LengthKey) then
  begin
    Target := Intrinsics[inStringPrototype];
    if Cache^.Shape = Target.Shape then
      Entry := Cache
    else if Cache^.Extra <> nil then
      Entry := FindCacheEntry(Cache, Target.Shape)
    else
      Entry := nil;
    if (Entry <> nil) and (Entry^.Holder = nil) and (Entry^.Generation = Target.Shape.Generation) then
      Exit(Target.GetSlot(Entry^.Slot));
    Target.PrepareKey(Self, Key);
    Slot := Target.Shape.Find(Key, Flags);
    if (Slot >= 0) and ((Flags and PropertyAccessor) = 0) then
    begin
      Cache := CacheEntryFor(Cache, Target.Shape);
      Cache^.Shape := Target.Shape;
      Cache^.Generation := Target.Shape.Generation;
      Cache^.Slot := Slot;
      Cache^.Holder := nil;
      Cache^.Prototype := nil;
      Exit(Target.GetSlot(Slot));
    end;
  end;
  Result := GetPropertyByKey(Self, Base, Key);
end;

function TJsInterpreterRealm.SetNamedSlow(Base, Key, Value: TJsValue; Cache: PJsPropertyCache; Strict: Boolean): Boolean;
var
  Target: TJsObject;
  OldShape, NewShape: TJsShape;
  Slot: Integer;
  Flags: Byte;
begin
  if not JsIsObject(Base) then
    Exit(SetPropertyByKey(Self, Base, Key, Value, Strict));
  Target := JsAsObject(Base);
  OldShape := Target.Shape;
  if not SetPropertyByKey(Self, Base, Key, Value, Strict) then
    Exit(False);
  Result := True;
  if ((Target.ObjectFlags and (ObjectExotic or ObjectLazyPrototype)) <> 0) or (Target.ObjectClass = ocArray) and
    (Key = LengthKey) then
    Exit;
  NewShape := Target.Shape;
  if NewShape = OldShape then
  begin
    Slot := NewShape.Find(Key, Flags);
    if (Slot >= 0) and ((Flags and (PropertyAccessor or PropertyWritable)) = PropertyWritable) then
    begin
      Cache := CacheEntryFor(Cache, NewShape);
      Cache^.Shape := NewShape;
      Cache^.Generation := NewShape.Generation;
      Cache^.Slot := Slot;
      Cache^.NewShape := nil;
      Cache^.Holder := nil;
    end;
  end
  else if (not NewShape.IsDictionary) and (NewShape.Parent = OldShape) and (NewShape.Key = Key) and
    (NewShape.Flags = PropertyDefault) then
  begin
    Cache := CacheEntryFor(Cache, OldShape);
    Cache^.Shape := OldShape;
    Cache^.Generation := 0;
    Cache^.Slot := NewShape.Slot;
    Cache^.NewShape := NewShape;
    Cache^.Epoch := Runtime.PrototypeEpoch;
    { No setter on this prototype chain: another chain (another realm's
      objects of the same shape) is checked again. }
    Cache^.Holder := Target.Proto;
    Cache^.HolderShape := nil;
  end;
end;

function TJsInterpreterRealm.DefineFieldSlow(Target: TJsObject; Key, Value: TJsValue; Cache: PJsPropertyCache): Boolean;
var
  OldShape, NewShape: TJsShape;
begin
  OldShape := Target.Shape;
  if not Target.CreateDataProperty(Self, Key, Value) then
  begin
    if HasException then
      Exit(False);
    ThrowNamingKey(Self, ekType, 'Cannot define property ', Key, '');
    Exit(False);
  end;
  NewShape := Target.Shape;
  if (not NewShape.IsDictionary) and (NewShape.Parent = OldShape) and (NewShape.Key = Key) and
    ((Target.ObjectFlags and ObjectExotic) = 0) then
  begin
    Cache^.Shape := OldShape;
    Cache^.Slot := NewShape.Slot;
    Cache^.NewShape := NewShape;
  end;
  Result := True;
end;

{ Globals }

function TJsInterpreterRealm.GetGlobal(Key: TJsValue; Cache: PJsPropertyCache; ForTypeof: Boolean): TJsValue;
var
  Slot: Integer;
  Flags: Byte;
  Found: Integer;
begin
  Slot := GlobalLexicals.Shape.Find(Key, Flags);
  if Slot >= 0 then
  begin
    Result := GlobalLexicals.GetSlot(Slot);
    if Result = JsHole then
      Exit(ThrowUninitialized(Key));
    Cache^.Holder := GlobalLexicals;
    Cache^.Shape := GlobalLexicals.Shape;
    Cache^.Generation := GlobalLexicals.Shape.Generation;
    Cache^.Slot := Slot;
    Cache^.Epoch := GlobalEpoch;
    Exit;
  end;
  GlobalObject.PrepareKey(Self, Key);
  Slot := GlobalObject.Shape.Find(Key, Flags);
  if (Slot >= 0) and ((Flags and PropertyAccessor) = 0) then
  begin
    Cache^.Holder := GlobalObject;
    Cache^.Shape := GlobalObject.Shape;
    Cache^.Generation := GlobalObject.Shape.Generation;
    Cache^.Slot := Slot;
    Cache^.Epoch := GlobalEpoch;
    Exit(GlobalObject.GetSlot(Slot));
  end;
  Found := GlobalObject.HasProperty(Self, Key);
  if Found < 0 then
    Exit(JsException);
  if Found = 0 then
  begin
    if ForTypeof then
      Exit(JsUndefined);
    Exit(ThrowNamingKey(Self, ekReference, '', Key, ' is not defined'));
  end;
  Result := GlobalObject.GetValue(Self, Key);
end;

function TJsInterpreterRealm.SetGlobal(Key, Value: TJsValue; Cache: PJsPropertyCache; Strict: Boolean): Boolean;
var
  Slot, Found: Integer;
  Flags: Byte;
begin
  Slot := GlobalLexicals.Shape.Find(Key, Flags);
  if Slot >= 0 then
  begin
    if GlobalLexicals.GetSlot(Slot) = JsHole then
    begin
      ThrowUninitialized(Key);
      Exit(False);
    end;
    if (Flags and PropertyWritable) = 0 then
    begin
      ThrowTypeError('Assignment to constant variable.');
      Exit(False);
    end;
    GlobalLexicals.SetSlot(Slot, Value);
    Cache^.Holder := GlobalLexicals;
    Cache^.Shape := GlobalLexicals.Shape;
    Cache^.Generation := GlobalLexicals.Shape.Generation;
    Cache^.Slot := Slot;
    Cache^.Epoch := GlobalEpoch;
    Exit(True);
  end;
  GlobalObject.PrepareKey(Self, Key);
  Slot := GlobalObject.Shape.Find(Key, Flags);
  if (Slot >= 0) and ((Flags and (PropertyAccessor or PropertyWritable)) = PropertyWritable) then
  begin
    GlobalObject.SetSlot(Slot, Value);
    Cache^.Holder := GlobalObject;
    Cache^.Shape := GlobalObject.Shape;
    Cache^.Generation := GlobalObject.Shape.Generation;
    Cache^.Slot := Slot;
    Cache^.Epoch := GlobalEpoch;
    Exit(True);
  end;
  if Strict then
  begin
    Found := GlobalObject.HasProperty(Self, Key);
    if Found < 0 then
      Exit(False);
    if Found = 0 then
    begin
      ThrowNamingKey(Self, ekReference, '', Key, ' is not defined');
      Exit(False);
    end;
  end;
  Result := SetPropertyByKey(Self, JsObjectValue(GlobalObject), Key, Value, Strict);
end;

function TJsInterpreterRealm.DeclareGlobalVar(Key, Value: TJsValue; HasValue: Boolean; Flags: Integer): Boolean;
begin
  Result := DeclareGlobalVarBinding(Self, GlobalLexicals, Key, Value, HasValue, Flags);
end;

function TJsInterpreterRealm.DeclareGlobalLexical(Key: TJsValue; IsConst: Boolean): Boolean;
var
  Flags: Byte;
  Desc: TJsPropertyDescriptor;
begin
  if (GlobalLexicals.Shape.Find(Key, Flags) >= 0) or ((GlobalObject.GetOwnProperty(Self, Key, Desc) > 0) and
    ((Desc.Flags and PropertyConfigurable) = 0)) then
  begin
    ThrowNamingKey(Self, ekSyntax, 'Identifier ''', Key, ''' has already been declared');
    Exit(False);
  end;
  if IsConst then
    GlobalLexicals.DefineData(Self, Key, JsHole, PropertyEnumerable)
  else
    GlobalLexicals.DefineData(Self, Key, JsHole, PropertyEnumerable or PropertyWritable);
  Inc(GlobalEpoch);
  Result := True;
end;

function TJsInterpreterRealm.DeleteGlobal(Key: TJsValue): TJsValue;
var
  Flags: Byte;
  Outcome: Integer;
begin
  if GlobalLexicals.Shape.Find(Key, Flags) >= 0 then
    Exit(JsFalse);
  Outcome := GlobalObject.DeleteProperty(Self, Key);
  if Outcome < 0 then
    Exit(JsException);
  Result := JsBoolean(Outcome > 0);
end;

{ Classes }

function TJsInterpreterRealm.MakeClass(Constructor_: TJsValue; Heritage: TJsValue; HasHeritage: Boolean;
  out Prototype: TJsObject): Boolean;
var
  ProtoParent, ConstructorParent: TJsObject;
  ParentPrototype: TJsValue;
  Closure: TJsClosure;
begin
  Result := False;
  Prototype := nil;
  ProtoParent := Intrinsics[inObjectPrototype];
  ConstructorParent := Intrinsics[inFunctionPrototype];
  if HasHeritage then
  begin
    if Heritage = JsNull then
      ProtoParent := nil
    else
    begin
      if not JsIsConstructor(Heritage) then
      begin
        ThrowTypeError('Class extends value ' + ValueToPascal(Self, Heritage) + ' is not a constructor or null');
        Exit;
      end;
      ParentPrototype := JsAsObject(Heritage).GetValue(Self, PrototypeKey);
      if ParentPrototype = JsException then
        Exit;
      if ParentPrototype = JsNull then
        ProtoParent := nil
      else if JsIsObject(ParentPrototype) then
        ProtoParent := JsAsObject(ParentPrototype)
      else
      begin
        ThrowTypeError('Class extends value does not have valid prototype property');
        Exit;
      end;
      ConstructorParent := JsAsObject(Heritage);
    end;
  end;
  Prototype := NewObject(ProtoParent);
  if ProtoParent <> nil then
    NoteIsPrototype(ProtoParent);
  NoteIsPrototype(ConstructorParent);
  Closure := TJsClosure(JsAsObject(Constructor_));
  Closure.Proto := ConstructorParent;
  Closure.ObjectFlags := (Closure.ObjectFlags or ObjectConstructor) and not ObjectLazyPrototype;
  Closure.DefineData(Self, PrototypeKey, JsObjectValue(Prototype), 0);
  Prototype.DefineData(Self, ConstructorKey, Constructor_, PropertyHidden);
  Closure.HomeObject := Prototype;
  NoteIsPrototype(Prototype);
  Result := True;
end;

function TJsInterpreterRealm.FindPrivate(Target: TJsValue; Name: TJsValue; out Holder: TJsObject; out Slot: Integer;
  out Flags: Byte): Boolean;
begin
  Holder := nil;
  Slot := -1;
  Flags := 0;
  if not JsIsObject(Target) then
    Exit(False);
  Holder := JsAsObject(Target);
  Slot := Holder.Shape.Find(Name, Flags);
  Result := Slot >= 0;
end;

function PrivateDescription(R: TJsRealm; Name: TJsValue): string;
begin
  if JsAsSymbol(Name).Description <> nil then
    Result := StringToUtf8(R.Heap, JsAsSymbol(Name).Description)
  else
    Result := '#<private>';
end;

function TJsInterpreterRealm.GetPrivate(Target, Name: TJsValue): TJsValue;
var
  Holder: TJsObject;
  Slot: Integer;
  Flags: Byte;
  Pair: TJsAccessorPair;
begin
  if not FindPrivate(Target, Name, Holder, Slot, Flags) then
    Exit(ThrowTypeError('Cannot read private member ' + PrivateDescription(Self, Name) +
      ' from an object whose class did not declare it'));
  if (Flags and PropertyAccessor) = 0 then
    Exit(Holder.GetSlot(Slot));
  Pair := TJsAccessorPair(JsAsCell(Holder.GetSlot(Slot)));
  if Pair.Getter = JsUndefined then
    Exit(ThrowTypeError('''' + PrivateDescription(Self, Name) + ''' was defined without a getter'));
  Result := Call(Pair.Getter, Target, nil, 0);
end;

function TJsInterpreterRealm.SetPrivate(Target, Name, Value: TJsValue): Boolean;
var
  Holder: TJsObject;
  Slot: Integer;
  Flags: Byte;
  Pair: TJsAccessorPair;
begin
  Result := False;
  if not FindPrivate(Target, Name, Holder, Slot, Flags) then
  begin
    ThrowTypeError('Cannot write private member ' + PrivateDescription(Self, Name) +
      ' to an object whose class did not declare it');
    Exit;
  end;
  if (Flags and PropertyAccessor) = 0 then
  begin
    if (Flags and PropertyWritable) = 0 then
    begin
      ThrowTypeError('Private method ' + PrivateDescription(Self, Name) + ' is not writable');
      Exit;
    end;
    Holder.SetSlot(Slot, Value);
    Exit(True);
  end;
  Pair := TJsAccessorPair(JsAsCell(Holder.GetSlot(Slot)));
  if Pair.Setter = JsUndefined then
  begin
    ThrowTypeError('''' + PrivateDescription(Self, Name) + ''' was defined without a setter');
    Exit;
  end;
  Result := Call(Pair.Setter, Target, @Value, 1) <> JsException;
end;

function TJsInterpreterRealm.DefinePrivate(Target, Name, Value, Getter, Setter: TJsValue;
  IsAccessor: Boolean; Writable: Boolean): Boolean;
var
  Holder: TJsObject;
  Slot: Integer;
  Flags: Byte;
  Pair: TJsAccessorPair;
begin
  Result := False;
  if not JsIsObject(Target) then
  begin
    ThrowTypeError('Cannot define a private member on a non-object');
    Exit;
  end;
  if FindPrivate(Target, Name, Holder, Slot, Flags) then
  begin
    { The getter and the setter of one name come one by one; a half
      already there is a second initialisation. }
    if IsAccessor and ((Flags and PropertyAccessor) <> 0) then
    begin
      Pair := TJsAccessorPair(JsAsCell(Holder.GetSlot(Slot)));
      if ((Getter = JsUndefined) or (Pair.Getter = JsUndefined)) and
        ((Setter = JsUndefined) or (Pair.Setter = JsUndefined)) then
      begin
        if Getter <> JsUndefined then
          Pair.Getter := Getter;
        if Setter <> JsUndefined then
          Pair.Setter := Setter;
        Exit(True);
      end;
    end;
    ThrowTypeError('Cannot initialize ' + PrivateDescription(Self, Name) + ' twice on the same object');
    Exit;
  end;
  { Added to the object itself, whatever it is (a proxy's traps are
    not asked, a frozen object takes it). }
  Holder := JsAsObject(Target);
  if IsAccessor then
  begin
    Pair := TJsAccessorPair.Create;
    Heap.Register(Pair, ckAccessor);
    Pair.Getter := Getter;
    Pair.Setter := Setter;
    Holder.AddPrivateElement(Self, Name, PropertyAccessor, JsCellValue(JsObjectBase, Pair));
  end
  else if Writable then
    Holder.AddPrivateElement(Self, Name, PropertyWritable, Value)
  else
    Holder.AddPrivateElement(Self, Name, 0, Value);
  Result := True;
end;

{ for-in }

function TJsInterpreterRealm.ForInStart(Value: TJsValue): TJsValue;
var
  Iterator: TJsForInIterator;
  Target, Walk: TJsObject;
  Own: TJsValueList;
  Seen: TJsValueList;
  Index, Position, Count, SeenCount: Integer;
  Key: TJsValue;
  Desc: TJsPropertyDescriptor;
  Duplicate: Boolean;
  Found: Integer;
begin
  Iterator := TJsForInIterator(NewObjectOfClass(TJsForInIterator, nil, ocForIn));
  Result := JsObjectValue(Iterator);
  if JsIsNullish(Value) then
    Exit;
  Value := ToObject(Self, Value);
  if Value = JsException then
    Exit(JsException);
  Target := JsAsObject(Value);
  Iterator.Target := Target;
  Count := 0;
  Seen := nil;
  SeenCount := 0;
  Walk := Target;
  while Walk <> nil do
  begin
    if not Walk.OwnPropertyKeys(Self, KeysStrings, Own) then
      Exit(JsException);
    for Index := 0 to High(Own) do
    begin
      Key := Own[Index];
      Duplicate := False;
      if Walk <> Target then
        for Position := 0 to SeenCount - 1 do
          if Seen[Position] = Key then
          begin
            Duplicate := True;
            Break;
          end;
      if Duplicate then
        Continue;
      if SeenCount >= Length(Seen) then
        SetLength(Seen, Length(Seen) * 2 + 16);
      Seen[SeenCount] := Key;
      Inc(SeenCount);
      Found := Walk.GetOwnProperty(Self, Key, Desc);
      if Found < 0 then
        Exit(JsException);
      if (Found > 0) and ((Desc.Flags and PropertyEnumerable) <> 0) then
      begin
        if Count >= Length(Iterator.Keys) then
          SetLength(Iterator.Keys, Length(Iterator.Keys) * 2 + 8);
        Iterator.Keys[Count] := Key;
        Inc(Count);
      end;
    end;
    if not Walk.GetPrototype(Self, Walk) then
      Exit(JsException);
  end;
  SetLength(Iterator.Keys, Count);
end;

function TJsInterpreterRealm.ForInNext(Iterator: TJsForInIterator; out Key: TJsValue): Integer;
var
  Found: Integer;
begin
  Key := JsUndefined;
  while Iterator.Position < Length(Iterator.Keys) do
  begin
    Key := Iterator.Keys[Iterator.Position];
    Inc(Iterator.Position);
    { Deleted while iterating: skipped. }
    Found := Iterator.Target.HasProperty(Self, Key);
    if Found < 0 then
      Exit(-1);
    if Found > 0 then
    begin
      Key := KeyToStringValue(Self, Key);
      Exit(1);
    end;
  end;
  Result := 0;
end;

function TJsInterpreterRealm.FindHandler(Frame: PJsFrame; IsReturnCompletion: Boolean): Integer;
var
  Index, PC: Integer;
  Code: TJsCode;
begin
  Code := Frame^.Code;
  PC := Frame^.PC;
  for Index := 0 to High(Code.Handlers) do
    if (PC >= Code.Handlers[Index].StartPC) and (PC < Code.Handlers[Index].EndPC) and
      (Code.Handlers[Index].IsFinally or not IsReturnCompletion) then
      Exit(Index);
  Result := -1;
end;

function AsyncResume(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Realm: TJsInterpreterRealm;
  Suspension: TJsSuspension;
  Outcome, Reason: TJsValue;
  Promise: TJsPromise;
begin
  Realm := TJsInterpreterRealm(R);
  Suspension := TJsSuspension(JsAsObject(Callee.Data));
  Result := JsUndefined;
  if Suspension.IsAsyncGenerator then
  begin
    { Async generators resume through their own driver. }
    Outcome := Realm.Call(Callee.Data2, JsObjectValue(Suspension), PJsValue(Args), ArgCount);
    Exit(Outcome);
  end;
  Outcome := Realm.ResumeSuspension(Suspension, Callee.Magic, Arg(Args, ArgCount, 0));
  Promise := TJsPromise(JsAsObject(Suspension.Promise));
  if Outcome = JsException then
  begin
    if R.Runtime.Terminating then
      Exit(JsException);
    Reason := R.Runtime.TakeException;
    RejectPromise(R, Promise, Reason);
  end
  else if not Realm.LastExitSuspended then
    ResolvePromise(R, Promise, Outcome);
end;

{ The loop }

{ A Pascal exception raised under the loop (by a built-in, a host
  callback, the runtime's own range checks) would otherwise unwind past
  the frames of the script, leaving them on the frame stack. It becomes
  a JavaScript exception thrown at the instruction the topmost frame
  stands on, and the loop is entered again to unwind it: a catch in the
  script takes it like any other. An EJsError (a host call that let a
  script's exception out) throws what the script threw; an EOutOfMemory
  goes on (the process cannot be trusted to allocate the error); others
  are InternalErrors naming the Pascal class. Nested runs catch their
  own first, so the topmost frame belongs to this run. }
function TJsInterpreterRealm.Run(StartThrowing: Boolean): TJsValue;
var
  EntryFrameCount, EntryRunDepth, EntryRootMark: Integer;
begin
  EntryFrameCount := FFrameCount;
  EntryRunDepth := FRunDepth;
  EntryRootMark := Runtime.RootMark;
  repeat
    try
      Exit(RunLoop(StartThrowing));
    except
      on Fault: Exception do
      begin
        if (Fault is EOutOfMemory) or (FFrameCount < EntryFrameCount) then
          raise;
        FRunDepth := EntryRunDepth;
        Runtime.PopRoots(EntryRootMark);
        if not ThrowPascalException(Fault) then
          raise;
      end;
    end;
    StartThrowing := True;
  until False;
end;

function TJsInterpreterRealm.ThrowPascalException(Fault: Exception): Boolean;
var
  Error: EJsError;
begin
  if Fault is EJsError then
  begin
    Error := EJsError(Fault);
    if not Error.HasThrown then
      Exit(False);
    Throw(Error.Thrown);
    Runtime.Terminating := Error.WasTerminating;
    Exit(True);
  end;
  if Assigned(PascalExceptionReporter) then
    PascalExceptionReporter(Fault);
  { A termination under way stays one. }
  if Runtime.Terminating and Runtime.HasException then
    Exit(True);
  Runtime.Terminating := False;
  ThrowError(ekInternal, Fault.ClassName + ': ' + Fault.Message);
  Result := True;
end;

function TJsInterpreterRealm.RunLoop(StartThrowing: Boolean): TJsValue;
var
  FrameIndex, EntryIndex, PC, Handler, Index, Count: Integer;
  Frame: PJsFrame;
  CodeObject: TJsCode;
  Code: PLongInt;
  Regs: PJsValue;
  Constants: PJsValue;
  Op: TJsOpcode;
  A, B, Value, Key, Outcome, Callee: TJsValue;
  Target: TJsObject;
  Cache: PJsPropertyCache;
  Environment: TJsEnvironment;
  X, Y: LongInt;
  Wide: Int64;
  DA, DB: Double;
  Closure: TJsClosure;
  Native: TJsNativeFunction;
  Comparison: Integer;
  Equal: Boolean;
  Flags: Byte;
  Text: TJsString;
  Suspension: TJsSuspension;
  Prototype: TJsObject;
  Completion: TJsReturnCompletion;
  Iterator: TJsIteratorRecord;
  List: TJsValueList;
  ArrayValue: TJsArray;
  ReturnValue: TJsValue;
  Promise: TJsPromise;
  OnFulfilled, OnRejected: TJsNativeFunction;
  IsReturnCompletion: Boolean;
  Slot: Integer;
  PrivateName: TJsSymbol;
  TypeofCache: TJsPropertyCache;
  Descriptor: TJsPropertyDescriptor;
  TypedArray: TJsTypedArray;
  Address: PByte;
  Binding: ^TJsImportBinding;
  Module: TJsModule;
  Entry: PJsPropertyCache;
label
  ReloadFrame, DispatchLoop, Unwind, DoReturn, Finished;
begin
  Inc(FRunDepth);
  EntryIndex := FFrameCount - 1;
  FrameIndex := EntryIndex;
  Result := JsUndefined;
  if StartThrowing then
    goto Unwind;
  if not Safepoint then
    goto Unwind;
ReloadFrame:
  Frame := @FFrames^[FrameIndex];
  CodeObject := Frame^.Code;
  if (CodeObject.Caches = nil) and (CodeObject.CacheCount > 0) then
    Heap.Account(CodeObject.AllocateCaches);
  Code := @CodeObject.Instructions[0];
  Regs := @FStack[Frame^.Base];
  Constants := @CodeObject.Constants[0];
  PC := Frame^.PC;
DispatchLoop:
  while True do
  begin
    Frame^.PC := PC;
    Op := TJsOpcode(Code[PC]);
    case Op of
      opNop:
        Inc(PC);
      opLoadUndefined:
        begin
          Regs[Code[PC + 1]] := JsUndefined;
          Inc(PC, 2);
        end;
      opLoadNull:
        begin
          Regs[Code[PC + 1]] := JsNull;
          Inc(PC, 2);
        end;
      opLoadTrue:
        begin
          Regs[Code[PC + 1]] := JsTrue;
          Inc(PC, 2);
        end;
      opLoadFalse:
        begin
          Regs[Code[PC + 1]] := JsFalse;
          Inc(PC, 2);
        end;
      opLoadHole:
        begin
          Regs[Code[PC + 1]] := JsHole;
          Inc(PC, 2);
        end;
      opLoadInteger:
        begin
          Regs[Code[PC + 1]] := JsInteger(Code[PC + 2]);
          Inc(PC, 3);
        end;
      opLoadConstant:
        begin
          Regs[Code[PC + 1]] := Constants[Code[PC + 2]];
          Inc(PC, 3);
        end;
      opMove:
        begin
          Regs[Code[PC + 1]] := Regs[Code[PC + 2]];
          Inc(PC, 3);
        end;
      opGetEnvironment, opGetEnvironmentChecked:
        begin
          Environment := Frame^.Environment;
          for Index := 1 to Code[PC + 2] do
            Environment := Environment.Parent;
          Value := Environment.Slots^[Code[PC + 3]];
          if (Op = opGetEnvironmentChecked) and (Value = JsHole) then
          begin
            ThrowReferenceError('Cannot access ''' + ValueToPascal(Self, Constants[Code[PC + 4]]) +
              ''' before initialization');
            goto Unwind;
          end;
          Regs[Code[PC + 1]] := Value;
          if Op = opGetEnvironment then
            Inc(PC, 4)
          else
            Inc(PC, 5);
        end;
      opSetEnvironment, opSetEnvironmentChecked:
        begin
          Environment := Frame^.Environment;
          for Index := 1 to Code[PC + 1] do
            Environment := Environment.Parent;
          if (Op = opSetEnvironmentChecked) and (Environment.Slots^[Code[PC + 2]] = JsHole) then
          begin
            ThrowReferenceError('Cannot access ''' + ValueToPascal(Self, Constants[Code[PC + 4]]) +
              ''' before initialization');
            goto Unwind;
          end;
          Environment.Slots^[Code[PC + 2]] := Regs[Code[PC + 3]];
          if Op = opSetEnvironment then
            Inc(PC, 4)
          else
            Inc(PC, 5);
        end;
      opCheckInitialized:
        begin
          if Regs[Code[PC + 1]] = JsHole then
          begin
            ThrowReferenceError('Cannot access ''' + ValueToPascal(Self, Constants[Code[PC + 2]]) +
              ''' before initialization');
            goto Unwind;
          end;
          Inc(PC, 3);
        end;
      opGetGlobal:
        begin
          Cache := @CodeObject.Caches[Code[PC + 3]];
          Target := Cache^.Holder;
          { Only this realm's globals (code may be shared, Js.SharedScripts). }
          if ((Target = GlobalLexicals) or (Target = GlobalObject)) and (Target.Shape = Cache^.Shape) and
            (Target.Shape.Generation = Cache^.Generation) and (Cache^.Epoch = GlobalEpoch) then
          begin
            Value := Target.GetSlot(Cache^.Slot);
            if Value = JsHole then
            begin
              ThrowReferenceError('Cannot access ''' + ValueToPascal(Self, Constants[Code[PC + 2]]) +
                ''' before initialization');
              goto Unwind;
            end;
          end
          else
          begin
            Value := GetGlobal(Constants[Code[PC + 2]], Cache, False);
            if Value = JsException then
              goto Unwind;
          end;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opTypeofGlobal:
        begin
          TypeofCache := Default(TJsPropertyCache);
          Value := GetGlobal(Constants[Code[PC + 2]], @TypeofCache, True);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := TypeofValue(Self, Value);
          Inc(PC, 3);
        end;
      opSetGlobal:
        begin
          Cache := @CodeObject.Caches[Code[PC + 3]];
          Target := Cache^.Holder;
          { Filled only for writable data bindings by SetGlobal; this realm's. }
          if ((Target = GlobalLexicals) or (Target = GlobalObject)) and (Target.Shape = Cache^.Shape) and
            (Target.Shape.Generation = Cache^.Generation) and
            (Cache^.Epoch = GlobalEpoch) and (Target.GetSlot(Cache^.Slot) <> JsHole) then
          begin
            Target.SetSlot(Cache^.Slot, Regs[Code[PC + 1]]);
            Inc(PC, 5);
            Continue;
          end;
          if not SetGlobal(Constants[Code[PC + 2]], Regs[Code[PC + 1]], Cache, Code[PC + 4] <> 0) then
            goto Unwind;
          Inc(PC, 5);
        end;
      opDeclareGlobalVar:
        begin
          if Code[PC + 2] >= 0 then
            Equal := DeclareGlobalVar(Constants[Code[PC + 1]], Regs[Code[PC + 2]], True, Code[PC + 3])
          else
            Equal := DeclareGlobalVar(Constants[Code[PC + 1]], JsUndefined, False, Code[PC + 3]);
          if not Equal then
            goto Unwind;
          Inc(PC, 4);
        end;
      opCheckGlobalDeclaration:
        begin
          if not CheckGlobalDeclaration(Self, GlobalLexicals, Constants[Code[PC + 1]], Code[PC + 2]) then
            goto Unwind;
          Inc(PC, 3);
        end;
      opDeclareGlobalLexical:
        begin
          if not DeclareGlobalLexical(Constants[Code[PC + 1]], Code[PC + 2] <> 0) then
            goto Unwind;
          Inc(PC, 3);
        end;
      opInitializeGlobalLexical:
        begin
          Slot := GlobalLexicals.Shape.Find(Constants[Code[PC + 1]], Flags);
          if Slot >= 0 then
            GlobalLexicals.SetSlot(Slot, Regs[Code[PC + 2]]);
          Inc(PC, 3);
        end;
      opDeleteGlobal:
        begin
          Value := DeleteGlobal(Constants[Code[PC + 2]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 3);
        end;
      opPushScope:
        begin
          Frame^.Environment := NewEnvironment(Heap, Frame^.Environment, Code[PC + 1]);
          Inc(Frame^.EnvironmentDepth);
          Inc(PC, 2);
        end;
      opPopScope:
        begin
          Frame^.Environment := Frame^.Environment.Parent;
          Dec(Frame^.EnvironmentDepth);
          Inc(PC);
        end;
      opCopyScope:
        begin
          Environment := Frame^.Environment;
          Frame^.Environment := NewEnvironment(Heap, Environment.Parent, Environment.Count);
          if Environment.Count > 0 then
            Move(Environment.Slots^[0], Frame^.Environment.Slots^[0], Environment.Count * SizeOf(TJsValue));
          Inc(PC);
        end;
      opThrowConstAssign:
        begin
          ThrowTypeError('Assignment to constant variable.');
          goto Unwind;
        end;
      opThrowReference:
        begin
          ThrowReferenceError(ValueToPascal(Self, Constants[Code[PC + 1]]));
          goto Unwind;
        end;
      opClosure:
        begin
          Regs[Code[PC + 1]] := JsObjectValue(NewClosure(CodeObject.Functions[Code[PC + 2]], Frame^.Environment));
          Inc(PC, 3);
        end;
      opLoadHome:
        begin
          Target := Frame^.Callee;
          if IsClosure(Target) and (TJsClosure(Target).HomeObject <> nil) then
            Regs[Code[PC + 1]] := JsObjectValue(TJsClosure(Target).HomeObject)
          else
            Regs[Code[PC + 1]] := JsUndefined;
          Inc(PC, 2);
        end;
      opLoadNewTarget:
        begin
          Regs[Code[PC + 1]] := Frame^.NewTarget;
          Inc(PC, 2);
        end;
      opLoadCallee:
        begin
          Regs[Code[PC + 1]] := Regs[-2];
          Inc(PC, 2);
        end;
      opNewObject:
        begin
          Regs[Code[PC + 1]] := JsObjectValue(NewPlainObject);
          Inc(PC, 2);
        end;
      opNewArray:
        begin
          ArrayValue := NewArray(0);
          if Code[PC + 2] > 0 then
            ArrayValue.EnsureElementCapacity(Self, Code[PC + 2]);
          Regs[Code[PC + 1]] := JsObjectValue(ArrayValue);
          Inc(PC, 3);
        end;
      opGetNamed:
        begin
          A := Regs[Code[PC + 2]];
          Cache := @CodeObject.Caches[Code[PC + 4]];
          if JsIsObject(A) then
          begin
            Target := JsAsObject(A);
            if (Target.Shape = Cache^.Shape) and (Target.Shape.Generation = Cache^.Generation) then
            begin
              if Cache^.Holder = nil then
              begin
                Regs[Code[PC + 1]] := Target.GetSlot(Cache^.Slot);
                Inc(PC, 5);
                Continue;
              end;
              if (Target.Proto = Cache^.Holder) and (Cache^.Holder.Shape = Cache^.HolderShape) then
              begin
                Regs[Code[PC + 1]] := Cache^.Holder.GetSlot(Cache^.Slot);
                Inc(PC, 5);
                Continue;
              end;
            end
            else if Cache^.Extra <> nil then
            begin
              { A site that has seen several shapes. }
              Entry := FindCacheEntry(Cache, Target.Shape);
              if (Entry <> nil) and (Target.Shape.Generation = Entry^.Generation) then
              begin
                if Entry^.Holder = nil then
                begin
                  Regs[Code[PC + 1]] := Target.GetSlot(Entry^.Slot);
                  Inc(PC, 5);
                  Continue;
                end;
                if (Target.Proto = Entry^.Holder) and (Entry^.Holder.Shape = Entry^.HolderShape) then
                begin
                  Regs[Code[PC + 1]] := Entry^.Holder.GetSlot(Entry^.Slot);
                  Inc(PC, 5);
                  Continue;
                end;
              end;
            end;
          end;
          Value := GetNamedSlow(A, Constants[Code[PC + 3]], Cache);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 5);
        end;
      opGetLength:
        begin
          A := Regs[Code[PC + 2]];
          if JsIsObject(A) and (JsAsObject(A).ObjectClass = ocArray) then
            Regs[Code[PC + 1]] := JsNumber(TJsArray(JsAsObject(A)).ArrayLength)
          else if JsIsObject(A) and (JsAsObject(A).ObjectClass = ocTypedArray) and
            TypedArrayLengthIntact(JsAsObject(A)) then
            Regs[Code[PC + 1]] := JsNumber(TJsTypedArray(JsAsObject(A)).CurrentLength)
          else if JsIsString(A) then
            Regs[Code[PC + 1]] := JsInteger(JsAsString(A).Length)
          else
          begin
            { Any other object's length: through the site's cache, as a
              named get (a function's, an array-like's, a getter's). }
            Cache := @CodeObject.Caches[Code[PC + 3]];
            if JsIsObject(A) and (JsAsObject(A).Shape = Cache^.Shape) and
              (JsAsObject(A).Shape.Generation = Cache^.Generation) and (Cache^.Holder = nil) then
              Value := JsAsObject(A).GetSlot(Cache^.Slot)
            else if JsIsObject(A) and (JsAsObject(A).Shape = Cache^.Shape) and
              (JsAsObject(A).Shape.Generation = Cache^.Generation) and (JsAsObject(A).Proto = Cache^.Holder) and
              (Cache^.Holder.Shape = Cache^.HolderShape) then
              Value := Cache^.Holder.GetSlot(Cache^.Slot)
            else
              Value := GetNamedSlow(A, LengthKey, Cache);
            if Value = JsException then
              goto Unwind;
            Regs[Code[PC + 1]] := Value;
          end;
          Inc(PC, 4);
        end;
      opSetNamed, opSetNamedStrict:
        begin
          { A cached addition skips prototypes: theirs go the slow way, which
            bumps the prototype shape epoch. }
          A := Regs[Code[PC + 1]];
          Cache := @CodeObject.Caches[Code[PC + 4]];
          if JsIsObject(A) then
          begin
            Target := JsAsObject(A);
            if Target.Shape = Cache^.Shape then
            begin
              if Cache^.NewShape = nil then
              begin
                if Target.Shape.Generation = Cache^.Generation then
                begin
                  Target.SetSlot(Cache^.Slot, Regs[Code[PC + 3]]);
                  Inc(PC, 5);
                  Continue;
                end;
              end
              else if (Cache^.Epoch = Runtime.PrototypeEpoch) and (Target.Proto = Cache^.Holder) and
                ((Target.ObjectFlags and (ObjectExtensible or ObjectIsPrototype)) = ObjectExtensible) then
              begin
                Target.EnsureSlotCapacity(Self, Cache^.Slot + 1);
                Target.Shape := Cache^.NewShape;
                Target.SetSlot(Cache^.Slot, Regs[Code[PC + 3]]);
                Inc(PC, 5);
                Continue;
              end;
            end
            else if Cache^.Extra <> nil then
            begin
              Entry := FindCacheEntry(Cache, Target.Shape);
              if Entry <> nil then
              begin
                if Entry^.NewShape = nil then
                begin
                  if Target.Shape.Generation = Entry^.Generation then
                  begin
                    Target.SetSlot(Entry^.Slot, Regs[Code[PC + 3]]);
                    Inc(PC, 5);
                    Continue;
                  end;
                end
                else if (Entry^.Epoch = Runtime.PrototypeEpoch) and (Target.Proto = Entry^.Holder) and
                  ((Target.ObjectFlags and (ObjectExtensible or ObjectIsPrototype)) = ObjectExtensible) then
                begin
                  Target.EnsureSlotCapacity(Self, Entry^.Slot + 1);
                  Target.Shape := Entry^.NewShape;
                  Target.SetSlot(Entry^.Slot, Regs[Code[PC + 3]]);
                  Inc(PC, 5);
                  Continue;
                end;
              end;
            end;
          end;
          if not SetNamedSlow(A, Constants[Code[PC + 2]], Regs[Code[PC + 3]], Cache,
            ((CodeObject.Flags and CodeStrict) <> 0) or (Op = opSetNamedStrict)) then
            goto Unwind;
          Inc(PC, 5);
        end;
      opGetIndex:
        begin
          A := Regs[Code[PC + 2]];
          Key := Regs[Code[PC + 3]];
          if JsIsInteger(Key) and JsIsObject(A) then
          begin
            Target := JsAsObject(A);
            X := JsAsInteger(Key);
            if (X >= 0) and (X < Target.ElementCount) and ((Target.ObjectFlags and ObjectExotic) = 0) then
            begin
              Value := Target.Elements^[X];
              if Value <> JsHole then
              begin
                Regs[Code[PC + 1]] := Value;
                Inc(PC, 4);
                Continue;
              end;
            end
            else if (Target.ObjectClass = ocTypedArray) and (X >= 0) then
            begin
              TypedArray := TJsTypedArray(Target);
              if X < TypedArray.CurrentLength then
              begin
                Address := TypedArray.ElementAddress(X);
                case TypedArray.ElementKind of
                  taUint8, taUint8Clamped: Value := JsInteger(Address^);
                  taInt8: Value := JsInteger(ShortInt(Address^));
                  taInt16: Value := JsInteger(PSmallInt(Address)^);
                  taUint16: Value := JsInteger(PWord(Address)^);
                  taInt32: Value := JsInteger(PLongInt(Address)^);
                  taFloat64: Value := JsNumber(PDouble(Address)^);
                else
                  Value := ReadElement(Self, TypedArray.ElementKind, Address);
                end;
              end
              else
                Value := JsUndefined;
              Regs[Code[PC + 1]] := Value;
              Inc(PC, 4);
              Continue;
            end;
          end
          else if JsIsInteger(Key) and JsIsString(A) then
          begin
            Text := JsAsString(A);
            X := JsAsInteger(Key);
            if (X >= 0) and (X < Text.Length) then
            begin
              Text.Flatten(Heap);
              Regs[Code[PC + 1]] := JsStringValue(Runtime.CharacterString(Text.CharAt(X)));
              Inc(PC, 4);
              Continue;
            end;
          end;
          Value := GetProperty(Self, A, Key);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opSetIndex, opSetIndexStrict:
        begin
          A := Regs[Code[PC + 1]];
          Key := Regs[Code[PC + 2]];
          if JsIsInteger(Key) and JsIsObject(A) then
          begin
            Target := JsAsObject(A);
            X := JsAsInteger(Key);
            if (X >= 0) and ((Target.ObjectFlags and (ObjectExotic or ObjectElementsFrozen)) = 0) then
            begin
              if (X < Target.ElementCount) and (Target.Elements^[X] <> JsHole) then
              begin
                Target.Elements^[X] := Regs[Code[PC + 3]];
                Inc(PC, 4);
                Continue;
              end;
            end
            else if (Target.ObjectClass = ocTypedArray) and (X >= 0) then
            begin
              { A number (a BigInt for the BigInt kinds) needs no
                conversion that could run JavaScript. }
              Value := Regs[Code[PC + 3]];
              TypedArray := TJsTypedArray(Target);
              if (IsBigIntKind(TypedArray.ElementKind) and JsIsBigInt(Value)) or
                (not IsBigIntKind(TypedArray.ElementKind) and JsIsNumber(Value)) then
              begin
                if X < TypedArray.CurrentLength then
                begin
                  Address := TypedArray.ElementAddress(X);
                  if JsIsInteger(Value) and (TypedArray.ElementKind in [taInt8, taUint8, taInt32, taUint32]) then
                  begin
                    if TypedArray.ElementKind <= taUint8 then
                      Address^ := Byte(JsAsInteger(Value))
                    else
                      PLongInt(Address)^ := JsAsInteger(Value);
                  end
                  else if TypedArray.ElementKind = taFloat64 then
                    PDouble(Address)^ := JsNumberValue(Value)
                  else
                    WriteElement(Self, TypedArray.ElementKind, Address, Value);
                end;
                Inc(PC, 4);
                Continue;
              end;
            end;
          end;
          if not SetProperty(Self, A, Key, Regs[Code[PC + 3]], ((CodeObject.Flags and CodeStrict) <> 0) or
            (Op = opSetIndexStrict)) then
            goto Unwind;
          Inc(PC, 4);
        end;
      opDeleteNamed, opDeleteIndex, opDeleteNamedStrict, opDeleteIndexStrict:
        begin
          if Op in [opDeleteNamed, opDeleteNamedStrict] then
            Key := Constants[Code[PC + 3]]
          else
            Key := Regs[Code[PC + 3]];
          Value := DeleteProperty(Self, Regs[Code[PC + 2]], Key, ((CodeObject.Flags and CodeStrict) <> 0) or
            (Op in [opDeleteNamedStrict, opDeleteIndexStrict]));
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opDefineField:
        begin
          Target := JsAsObject(Regs[Code[PC + 1]]);
          Cache := @CodeObject.Caches[Code[PC + 4]];
          if (Target.Shape = Cache^.Shape) and (Cache^.NewShape <> nil) and
            ((Target.ObjectFlags and (ObjectExtensible or ObjectIsPrototype)) = ObjectExtensible) then
          begin
            Target.EnsureSlotCapacity(Self, Cache^.Slot + 1);
            Target.Shape := Cache^.NewShape;
            Target.SetSlot(Cache^.Slot, Regs[Code[PC + 3]]);
          end
          else if not DefineFieldSlow(Target, Constants[Code[PC + 2]], Regs[Code[PC + 3]], Cache) then
            goto Unwind;
          Inc(PC, 5);
        end;
      opDefineIndex:
        begin
          Key := Regs[Code[PC + 2]];
          if not (JsIsInteger(Key) or JsIsSymbol(Key) or (JsIsString(Key) and JsAsString(Key).IsAtom)) then
          begin
            Key := ToPropertyKey(Self, Key);
            if Key = JsException then
              goto Unwind;
          end;
          Target := JsAsObject(Regs[Code[PC + 1]]);
          if not Target.CreateDataProperty(Self, Key, Regs[Code[PC + 3]]) then
          begin
            if not HasException then
              ThrowTypeError('Cannot define property ' + KeyToPascal(Self, Key));
            goto Unwind;
          end;
          Inc(PC, 4);
        end;
      opDefineMethod, opDefineGetter, opDefineSetter:
        begin
          Target := JsAsObject(Regs[Code[PC + 1]]);
          Key := Regs[Code[PC + 2]];
          if not (JsIsInteger(Key) or JsIsSymbol(Key) or (JsIsString(Key) and JsAsString(Key).IsAtom)) then
          begin
            Key := ToPropertyKey(Self, Key);
            if Key = JsException then
              goto Unwind;
          end;
          Value := Regs[Code[PC + 3]];
          if Code[PC + 4] <> 0 then
            Flags := PropertyEnumerable or PropertyConfigurable
          else
            Flags := PropertyConfigurable;
          case Op of
            opDefineMethod:
              Comparison := Target.DefineOwnProperty(Self, Key, DataDescriptor(Value, Flags or PropertyWritable), True);
            opDefineGetter:
              begin
                { Only the getter: a setter defined before stays. }
                Descriptor := AccessorDescriptor(Value, JsUndefined, Flags);
                Descriptor.Present := Descriptor.Present and not HasSetter;
                Comparison := Target.DefineOwnProperty(Self, Key, Descriptor, True);
              end;
          else
            Descriptor := AccessorDescriptor(JsUndefined, Value, Flags);
            Descriptor.Present := Descriptor.Present and not HasGetter;
            Comparison := Target.DefineOwnProperty(Self, Key, Descriptor, True);
          end;
          if Comparison < 0 then
            goto Unwind;
          Inc(PC, 5);
        end;
      opSetPrototypeLiteral:
        begin
          Value := Regs[Code[PC + 2]];
          if JsIsObject(Value) then
            JsAsObject(Regs[Code[PC + 1]]).SetPrototype(Self, JsAsObject(Value))
          else if Value = JsNull then
            JsAsObject(Regs[Code[PC + 1]]).SetPrototype(Self, nil);
          Inc(PC, 3);
        end;
      opCopyDataProperties:
        begin
          if Code[PC + 3] >= 0 then
            Target := JsAsObject(Regs[Code[PC + 3]])
          else
            Target := nil;
          if Code[PC + 3] >= 0 then
          begin
            Value := Regs[Code[PC + 2]];
            if JsIsNullish(Value) then
            begin
              ThrowTypeError('Cannot destructure ' + ValueToPascal(Self, Value));
              goto Unwind;
            end;
          end;
          if not CopyDataProperties(Self, JsAsObject(Regs[Code[PC + 1]]), Regs[Code[PC + 2]], Target) then
            goto Unwind;
          Inc(PC, 4);
        end;
      opArrayPush:
        begin
          ArrayValue := TJsArray(JsAsObject(Regs[Code[PC + 1]]));
          Index := ArrayValue.ArrayLength;
          if Index = ArrayValue.ElementCount then
          begin
            ArrayValue.EnsureElementCapacity(Self, Index + 1);
            ArrayValue.Elements^[Index] := Regs[Code[PC + 2]];
            ArrayValue.ElementCount := Index + 1;
            ArrayValue.ArrayLength := Index + 1;
          end
          else
            ArrayValue.CreateDataProperty(Self, JsInteger(Index), Regs[Code[PC + 2]]);
          Inc(PC, 3);
        end;
      opArrayHole:
        begin
          ArrayValue := TJsArray(JsAsObject(Regs[Code[PC + 1]]));
          ArrayValue.ArrayLength := ArrayValue.ArrayLength + 1;
          Inc(PC, 2);
        end;
      opArraySpread:
        begin
          if not SpreadInto(Self, TJsArray(JsAsObject(Regs[Code[PC + 1]])), Regs[Code[PC + 2]]) then
            goto Unwind;
          Inc(PC, 3);
        end;
      opGetSuperBase:
        begin
          Value := Regs[Code[PC + 2]];
          if not JsIsObject(Value) then
          begin
            ThrowError(ekSyntax, '''super'' keyword unexpected here');
            goto Unwind;
          end;
          if not JsAsObject(Value).GetPrototype(Self, Prototype) then
            goto Unwind;
          if Prototype = nil then
            Regs[Code[PC + 1]] := JsNull
          else
            Regs[Code[PC + 1]] := JsObjectValue(Prototype);
          Inc(PC, 3);
        end;
      opGetSuper:
        begin
          Value := Regs[Code[PC + 4]];
          if JsIsObject(Value) then
            Prototype := JsAsObject(Value)
          else
            Prototype := nil;
          Key := ToPropertyKey(Self, Regs[Code[PC + 3]]);
          if Key = JsException then
            goto Unwind;
          { The key register is the reference's own: converted once,
            for the store of a compound assignment too. }
          Regs[Code[PC + 3]] := Key;
          if Prototype = nil then
          begin
            ThrowTypeError('Cannot read properties of null');
            goto Unwind;
          end;
          Value := Prototype.Get(Self, Key, Regs[Code[PC + 2]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 5);
        end;
      opSetSuper:
        begin
          Value := Regs[Code[PC + 4]];
          if JsIsObject(Value) then
            Prototype := JsAsObject(Value)
          else
            Prototype := nil;
          Key := ToPropertyKey(Self, Regs[Code[PC + 2]]);
          if Key = JsException then
            goto Unwind;
          if Prototype = nil then
          begin
            ThrowTypeError('Cannot set properties of null');
            goto Unwind;
          end;
          Comparison := Prototype.SetValue(Self, Key, Regs[Code[PC + 3]], Regs[Code[PC + 1]]);
          if Comparison < 0 then
            goto Unwind;
          if (Comparison = 0) and ((CodeObject.Flags and CodeStrict) <> 0) then
          begin
            ThrowTypeError('Cannot assign to read only property ''' + KeyToPascal(Self, Key) + '''');
            goto Unwind;
          end;
          Inc(PC, 5);
        end;
      opGetPrivate:
        begin
          Value := GetPrivate(Regs[Code[PC + 2]], Regs[Code[PC + 3]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opSetPrivate:
        begin
          if not SetPrivate(Regs[Code[PC + 1]], Regs[Code[PC + 2]], Regs[Code[PC + 3]]) then
            goto Unwind;
          Inc(PC, 4);
        end;
      opDefinePrivate, opDefinePrivateMethod:
        begin
          if not DefinePrivate(Regs[Code[PC + 1]], Regs[Code[PC + 2]], Regs[Code[PC + 3]], JsUndefined,
            JsUndefined, False, Op = opDefinePrivate) then
            goto Unwind;
          Inc(PC, 4);
        end;
      opDefinePrivateAccessor:
        begin
          A := JsUndefined;
          B := JsUndefined;
          if Code[PC + 3] >= 0 then
            A := Regs[Code[PC + 3]];
          if Code[PC + 4] >= 0 then
            B := Regs[Code[PC + 4]];
          if not DefinePrivate(Regs[Code[PC + 1]], Regs[Code[PC + 2]], JsUndefined, A, B, True) then
            goto Unwind;
          Inc(PC, 5);
        end;
      opPrivateIn:
        begin
          Value := Regs[Code[PC + 3]];
          if not JsIsObject(Value) then
          begin
            ThrowTypeError('Cannot use ''in'' operator to search for a private field in ' + ValueToPascal(Self, Value));
            goto Unwind;
          end;
          Regs[Code[PC + 1]] := JsBoolean(JsAsObject(Value).Shape.Find(Regs[Code[PC + 2]], Flags) >= 0);
          Inc(PC, 4);
        end;
      opNewPrivateName:
        begin
          PrivateName := NewSymbol(Heap, JsAsString(Constants[Code[PC + 2]]));
          PrivateName.IsPrivate := True;
          Regs[Code[PC + 1]] := JsSymbolValue(PrivateName);
          Inc(PC, 3);
        end;
      opMakeClass:
        begin
          if Code[PC + 3] >= 0 then
            Equal := MakeClass(Regs[Code[PC + 2]], Regs[Code[PC + 3]], True, Prototype)
          else
            Equal := MakeClass(Regs[Code[PC + 2]], JsUndefined, False, Prototype);
          if not Equal then
            goto Unwind;
          Regs[Code[PC + 1]] := Regs[Code[PC + 2]];
          Regs[Code[PC + 1] + 1] := JsObjectValue(Prototype);
          Inc(PC, 4);
        end;
      opSetClassFields:
        begin
          TJsClosure(JsAsObject(Regs[Code[PC + 1]])).FieldInitializer := Regs[Code[PC + 2]];
          Inc(PC, 3);
        end;
      opRunClassFields:
        begin
          Value := Regs[Code[PC + 2]];
          if JsIsObject(Value) and IsClosure(JsAsObject(Value)) and
            JsIsCallable(TJsClosure(JsAsObject(Value)).FieldInitializer) then
          begin
            if Call(TJsClosure(JsAsObject(Value)).FieldInitializer, Regs[Code[PC + 1]], nil, 0) = JsException then
              goto Unwind;
          end;
          Inc(PC, 3);
        end;
      opSetClassSlot:
        begin
          Closure := TJsClosure(JsAsObject(Regs[Code[PC + 1]]));
          Index := Code[PC + 2];
          if Index >= Length(Closure.ClassSlots) then
            SetLength(Closure.ClassSlots, Index + 1);
          Closure.ClassSlots[Index] := Regs[Code[PC + 3]];
          Inc(PC, 4);
        end;
      opGetClassSlot:
        begin
          Closure := TJsClosure(JsAsObject(Regs[-2]));
          Regs[Code[PC + 1]] := Closure.ClassSlots[Code[PC + 2]];
          Inc(PC, 3);
        end;
      opSetHome:
        begin
          Value := Regs[Code[PC + 2]];
          if JsIsObject(Value) then
            TJsClosure(JsAsObject(Regs[Code[PC + 1]])).HomeObject := JsAsObject(Value);
          Inc(PC, 3);
        end;
      opSetFunctionName:
        begin
          case Code[PC + 3] of
            1: SetFunctionName(Self, JsAsObject(Regs[Code[PC + 1]]), Regs[Code[PC + 2]], 'get');
            2: SetFunctionName(Self, JsAsObject(Regs[Code[PC + 1]]), Regs[Code[PC + 2]], 'set');
          else
            SetFunctionName(Self, JsAsObject(Regs[Code[PC + 1]]), Regs[Code[PC + 2]], '');
          end;
          Inc(PC, 4);
        end;
      opAdd:
        begin
          A := Regs[Code[PC + 2]];
          B := Regs[Code[PC + 3]];
          if JsIsInteger(A) and JsIsInteger(B) then
          begin
            Wide := Int64(JsAsInteger(A)) + JsAsInteger(B);
            if (Wide >= -2147483648) and (Wide <= 2147483647) then
              Regs[Code[PC + 1]] := JsInteger(LongInt(Wide))
            else
              Regs[Code[PC + 1]] := JsDouble(Wide);
          end
          else if JsIsNumber(A) and JsIsNumber(B) then
            Regs[Code[PC + 1]] := JsNumber(JsNumberValue(A) + JsNumberValue(B))
          else if JsIsString(A) and JsIsString(B) then
          begin
            Value := ConcatValues(Self, JsAsString(A), JsAsString(B));
            if Value = JsException then
              goto Unwind;
            Regs[Code[PC + 1]] := Value;
          end
          else
          begin
            Value := AddValues(Self, A, B);
            if Value = JsException then
              goto Unwind;
            Regs[Code[PC + 1]] := Value;
          end;
          Inc(PC, 4);
        end;
      opSubtract:
        begin
          A := Regs[Code[PC + 2]];
          B := Regs[Code[PC + 3]];
          if JsIsInteger(A) and JsIsInteger(B) then
          begin
            Wide := Int64(JsAsInteger(A)) - JsAsInteger(B);
            if (Wide >= -2147483648) and (Wide <= 2147483647) then
              Regs[Code[PC + 1]] := JsInteger(LongInt(Wide))
            else
              Regs[Code[PC + 1]] := JsDouble(Wide);
          end
          else if JsIsNumber(A) and JsIsNumber(B) then
            Regs[Code[PC + 1]] := JsNumber(JsNumberValue(A) - JsNumberValue(B))
          else
          begin
            Value := Arithmetic(Self, opSubtract, A, B);
            if Value = JsException then
              goto Unwind;
            Regs[Code[PC + 1]] := Value;
          end;
          Inc(PC, 4);
        end;
      opMultiply:
        begin
          A := Regs[Code[PC + 2]];
          B := Regs[Code[PC + 3]];
          if JsIsInteger(A) and JsIsInteger(B) then
          begin
            Wide := Int64(JsAsInteger(A)) * JsAsInteger(B);
            if (Wide >= -2147483648) and (Wide <= 2147483647) and
              ((Wide <> 0) or ((JsAsInteger(A) >= 0) and (JsAsInteger(B) >= 0))) then
              Regs[Code[PC + 1]] := JsInteger(LongInt(Wide))
            else
              Regs[Code[PC + 1]] := JsNumber(Double(JsAsInteger(A)) * JsAsInteger(B));
          end
          else if JsIsNumber(A) and JsIsNumber(B) then
            Regs[Code[PC + 1]] := JsNumber(JsNumberValue(A) * JsNumberValue(B))
          else
          begin
            Value := Arithmetic(Self, opMultiply, A, B);
            if Value = JsException then
              goto Unwind;
            Regs[Code[PC + 1]] := Value;
          end;
          Inc(PC, 4);
        end;
      opDivide, opModulo, opExponent, opBitAnd, opBitOr, opBitXor, opShiftLeft, opShiftRight,
      opShiftRightUnsigned:
        begin
          A := Regs[Code[PC + 2]];
          B := Regs[Code[PC + 3]];
          if JsIsInteger(A) and JsIsInteger(B) then
          begin
            X := JsAsInteger(A);
            Y := JsAsInteger(B);
            case Op of
              opBitAnd: Value := JsInteger(X and Y);
              opBitOr: Value := JsInteger(X or Y);
              opBitXor: Value := JsInteger(X xor Y);
              opShiftLeft: Value := JsInteger(LongInt(LongWord(X) shl (Y and 31)));
              opShiftRight: Value := JsInteger(SarLongint(X, Y and 31));
              opShiftRightUnsigned: Value := JsNumber(LongWord(X) shr (Y and 31));
              opModulo:
                if (X >= 0) and (Y > 0) then
                  Value := JsInteger(X mod Y)
                else
                  Value := Arithmetic(Self, Op, A, B);
              opDivide:
                if (Y <> 0) and (X mod Y = 0) and not ((X = 0) and (Y < 0)) and
                  not ((X = -2147483647 - 1) and (Y = -1)) then
                  Value := JsInteger(X div Y)
                else
                  Value := Arithmetic(Self, Op, A, B);
            else
              Value := Arithmetic(Self, Op, A, B);
            end;
          end
          else if (Op = opDivide) and JsIsNumber(A) and JsIsNumber(B) and (JsNumberValue(B) <> 0) then
            Value := JsNumber(JsNumberValue(A) / JsNumberValue(B))
          else
            Value := Arithmetic(Self, Op, A, B);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opEqual, opNotEqual:
        begin
          A := Regs[Code[PC + 2]];
          B := Regs[Code[PC + 3]];
          if JsIsInteger(A) and JsIsInteger(B) then
            Equal := A = B
          else if not LooselyEquals(Self, A, B, Equal) then
            goto Unwind;
          Regs[Code[PC + 1]] := JsBoolean(Equal = (Op = opEqual));
          Inc(PC, 4);
        end;
      opStrictEqual:
        begin
          Regs[Code[PC + 1]] := JsBoolean(StrictEquals(Regs[Code[PC + 2]], Regs[Code[PC + 3]], Heap));
          Inc(PC, 4);
        end;
      opStrictNotEqual:
        begin
          Regs[Code[PC + 1]] := JsBoolean(not StrictEquals(Regs[Code[PC + 2]], Regs[Code[PC + 3]], Heap));
          Inc(PC, 4);
        end;
      opLess, opLessEqual, opGreater, opGreaterEqual:
        begin
          A := Regs[Code[PC + 2]];
          B := Regs[Code[PC + 3]];
          if JsIsInteger(A) and JsIsInteger(B) then
          begin
            X := JsAsInteger(A);
            Y := JsAsInteger(B);
            case Op of
              opLess: Equal := X < Y;
              opLessEqual: Equal := X <= Y;
              opGreater: Equal := X > Y;
            else
              Equal := X >= Y;
            end;
          end
          else if JsIsNumber(A) and JsIsNumber(B) then
          begin
            DA := JsNumberValue(A);
            DB := JsNumberValue(B);
            case Op of
              opLess: Equal := DA < DB;
              opLessEqual: Equal := DA <= DB;
              opGreater: Equal := DA > DB;
            else
              Equal := DA >= DB;
            end;
          end
          else
          begin
            case Op of
              opLess: Comparison := LessThan(Self, A, B, True);
              opLessEqual: Comparison := LessThan(Self, B, A, False);
              opGreater: Comparison := LessThan(Self, B, A, False);
            else
              Comparison := LessThan(Self, A, B, True);
            end;
            if Comparison < 0 then
              goto Unwind;
            if Op in [opLess, opGreater] then
              Equal := Comparison = 1
            else
              Equal := Comparison = 0;
          end;
          Regs[Code[PC + 1]] := JsBoolean(Equal);
          Inc(PC, 4);
        end;
      opInstanceof:
        begin
          Value := InstanceOf(Self, Regs[Code[PC + 2]], Regs[Code[PC + 3]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opIn:
        begin
          Value := HasPropertyValue(Self, Regs[Code[PC + 2]], Regs[Code[PC + 3]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opNegate, opBitNot, opIncrement, opDecrement, opToNumeric, opPlus:
        begin
          A := Regs[Code[PC + 2]];
          if JsIsInteger(A) then
          begin
            X := JsAsInteger(A);
            case Op of
              opIncrement:
                if X < 2147483647 then
                  Value := JsInteger(X + 1)
                else
                  Value := JsDouble(Double(X) + 1);
              opDecrement:
                if X > -2147483647 - 1 then
                  Value := JsInteger(X - 1)
                else
                  Value := JsDouble(Double(X) - 1);
              opNegate:
                if (X <> 0) and (X <> -2147483647 - 1) then
                  Value := JsInteger(-X)
                else
                  Value := JsDouble(-Double(X));
              opBitNot: Value := JsInteger(not X);
            else
              Value := A;
            end;
          end
          else if JsIsDouble(A) then
          begin
            DA := JsAsDouble(A);
            case Op of
              opIncrement: Value := JsNumber(DA + 1);
              opDecrement: Value := JsNumber(DA - 1);
              opNegate: Value := JsNumber(-DA);
              opBitNot: Value := JsInteger(not DoubleToInt32(DA));
            else
              Value := A;
            end;
          end
          else
          begin
            if Op = opPlus then
              Value := ToNumber(Self, A)
            else
              Value := UnaryArithmetic(Self, Op, A);
            if Value = JsException then
              goto Unwind;
          end;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 3);
        end;
      opNot:
        begin
          Regs[Code[PC + 1]] := JsBoolean(not ToBoolean(Regs[Code[PC + 2]]));
          Inc(PC, 3);
        end;
      opTypeof:
        begin
          Regs[Code[PC + 1]] := TypeofValue(Self, Regs[Code[PC + 2]]);
          Inc(PC, 3);
        end;
      opToPropertyKey:
        begin
          Value := ToPropertyKey(Self, Regs[Code[PC + 2]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 3);
        end;
      opToString:
        begin
          Value := ToStringValue(Self, Regs[Code[PC + 2]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 3);
        end;
      opVoid:
        begin
          Regs[Code[PC + 1]] := JsUndefined;
          Inc(PC, 3);
        end;
      opTemplateAppend:
        begin
          Value := Regs[Code[PC + 2]];
          if not JsIsString(Value) then
          begin
            if JsIsObject(Value) then
              Value := ToPrimitive(Self, Value, ptString);
            if Value <> JsException then
              Value := ToStringValue(Self, Value);
            if Value = JsException then
              goto Unwind;
          end;
          Value := ConcatValues(Self, JsAsString(Regs[Code[PC + 1]]), JsAsString(Value));
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 3);
        end;
      opJump:
        begin
          if Code[PC + 1] <= PC then
          begin
            PC := Code[PC + 1];
            Frame^.PC := PC;
            if (Heap.BytesAllocated >= Heap.Threshold) or Runtime.InterruptRequested then
              if not Safepoint then
                goto Unwind;
          end
          else
            PC := Code[PC + 1];
        end;
      opJumpIfTrue, opJumpIfFalse:
        begin
          Value := Regs[Code[PC + 1]];
          if Value = JsTrue then
            Equal := True
          else if Value = JsFalse then
            Equal := False
          else
            Equal := ToBoolean(Value);
          if Equal = (Op = opJumpIfTrue) then
          begin
            if Code[PC + 2] <= PC then
            begin
              PC := Code[PC + 2];
              Frame^.PC := PC;
              if not Safepoint then
                goto Unwind;
            end
            else
              PC := Code[PC + 2];
          end
          else
            Inc(PC, 3);
        end;
      opJumpIfNullish, opJumpIfNotNullish:
        begin
          if JsIsNullish(Regs[Code[PC + 1]]) = (Op = opJumpIfNullish) then
            PC := Code[PC + 2]
          else
            Inc(PC, 3);
        end;
      opJumpIfUndefined, opJumpIfNotUndefined:
        begin
          if (Regs[Code[PC + 1]] = JsUndefined) = (Op = opJumpIfUndefined) then
            PC := Code[PC + 2]
          else
            Inc(PC, 3);
        end;
      opJumpIfLessFalse, opJumpIfLessEqualFalse, opJumpIfGreaterFalse, opJumpIfGreaterEqualFalse:
        begin
          A := Regs[Code[PC + 1]];
          B := Regs[Code[PC + 2]];
          if JsIsInteger(A) and JsIsInteger(B) then
          begin
            X := JsAsInteger(A);
            Y := JsAsInteger(B);
            case Op of
              opJumpIfLessFalse: Equal := X < Y;
              opJumpIfLessEqualFalse: Equal := X <= Y;
              opJumpIfGreaterFalse: Equal := X > Y;
            else
              Equal := X >= Y;
            end;
          end
          else if JsIsNumber(A) and JsIsNumber(B) then
          begin
            DA := JsNumberValue(A);
            DB := JsNumberValue(B);
            case Op of
              opJumpIfLessFalse: Equal := DA < DB;
              opJumpIfLessEqualFalse: Equal := DA <= DB;
              opJumpIfGreaterFalse: Equal := DA > DB;
            else
              Equal := DA >= DB;
            end;
          end
          else
          begin
            case Op of
              opJumpIfLessFalse: Comparison := LessThan(Self, A, B, True);
              opJumpIfLessEqualFalse: Comparison := LessThan(Self, B, A, False);
              opJumpIfGreaterFalse: Comparison := LessThan(Self, B, A, False);
            else
              Comparison := LessThan(Self, A, B, True);
            end;
            if Comparison < 0 then
              goto Unwind;
            if Op in [opJumpIfLessFalse, opJumpIfGreaterFalse] then
              Equal := Comparison = 1
            else
              Equal := Comparison = 0;
          end;
          if Equal then
            Inc(PC, 4)
          else
            PC := Code[PC + 3];
        end;
      opJumpIfStrictEqualFalse, opJumpIfStrictNotEqualFalse:
        begin
          Equal := StrictEquals(Regs[Code[PC + 1]], Regs[Code[PC + 2]], Heap);
          if Equal = (Op = opJumpIfStrictEqualFalse) then
            Inc(PC, 4)
          else
            PC := Code[PC + 3];
        end;
      opCall, opCallMethod, opTailCall:
        begin
          Index := Code[PC + 2];
          Callee := Regs[Index];
          Count := Code[PC + 3];
          if JsIsObject(Callee) then
          begin
            Target := JsAsObject(Callee);
            if (Op = opTailCall) and IsClosure(Target) and
              ReplaceFrameWithCall(Frame, TJsClosure(Target), Index, Count) then
            begin
              FrameIndex := FFrameCount - 1;
              if (Heap.BytesAllocated >= Heap.Threshold) or Runtime.InterruptRequested then
                if not Safepoint then
                  goto Unwind;
              goto ReloadFrame;
            end;
            if IsClosure(Target) and ((TJsClosure(Target).Code.Flags and
              (CodeGenerator or CodeAsync or CodeClassConstructor)) = 0) and
              not IsForeign(TJsClosure(Target).Realm) then
            begin
              Frame^.PC := PC + 4;
              if not EnterFrame(TJsClosure(Target), Frame^.Base + Index + 2, Count, JsUndefined, 0,
                Frame^.Base + Code[PC + 1]) then
              begin
                Frame^.PC := PC;
                goto Unwind;
              end;
              FrameIndex := FFrameCount - 1;
              Frame := @FFrames^[FrameIndex];
              if (Heap.BytesAllocated >= Heap.Threshold) or Runtime.InterruptRequested then
                if not Safepoint then
                  goto Unwind;
              goto ReloadFrame;
            end;
            if IsNativeFunction(Target) and not IsForeign(TJsNativeFunction(Target).Realm) then
            begin
              Native := TJsNativeFunction(Target);
              Inc(FRunDepth);
              if Assigned(Native.Callback) then
                Value := Native.Callback(Self, Regs[Index + 1], PJsValueArray(@Regs[Index + 2]), Count, Native,
                  JsUndefined)
              else
                Value := Native.Method(Self, Regs[Index + 1], PJsValueArray(@Regs[Index + 2]), Count, Native,
                  JsUndefined);
              Dec(FRunDepth);
              Frame := @FFrames^[FrameIndex];
              if Value = JsException then
                goto Unwind;
              Regs[Code[PC + 1]] := Value;
              Inc(PC, 4);
              Continue;
            end;
          end;
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          Value := Call(Callee, Regs[Index + 1], @Regs[Index + 2], Count);
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opCallSpread, opNewSpread:
        begin
          Index := Code[PC + 2];
          ArrayValue := TJsArray(JsAsObject(Regs[Code[PC + 3]]));
          if not CreateListFromArrayLike(Self, JsObjectValue(ArrayValue), List) then
            goto Unwind;
          if Op = opCallSpread then
            Value := Call(Regs[Index], Regs[Index + 1], @List[0], Length(List))
          else
            Value := Construct(Regs[Index], @List[0], Length(List), Regs[Index]);
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opNew:
        begin
          Index := Code[PC + 2];
          Callee := Regs[Index];
          Count := Code[PC + 3];
          if JsIsObject(Callee) and IsClosure(JsAsObject(Callee)) and
            ((TJsClosure(JsAsObject(Callee)).Code.Flags and (CodeConstructor or CodeDerivedConstructor or
            CodeGenerator or CodeAsync)) = CodeConstructor) and JsIsConstructor(Callee) and
            not IsForeign(TJsClosure(JsAsObject(Callee)).Realm) then
          begin
            Closure := TJsClosure(JsAsObject(Callee));
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            Prototype := PrototypeFromConstructor(Self, Callee, inObjectPrototype);
            if Prototype = nil then
              goto Unwind;
            Regs[Index + 1] := JsObjectValue(NewObject(Prototype));
            Frame^.PC := PC + 4;
            if not EnterFrame(Closure, Frame^.Base + Index + 2, Count, Callee, FrameConstruct,
              Frame^.Base + Code[PC + 1]) then
            begin
              Frame^.PC := PC;
              goto Unwind;
            end;
            FrameIndex := FFrameCount - 1;
            goto ReloadFrame;
          end;
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          Value := Construct(Callee, @Regs[Index + 2], Count, Callee);
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opSuperCall:
        begin
          Value := SuperCall(Regs[Code[PC + 2]], Regs[Code[PC + 3]], @Regs[Code[PC + 4]], Code[PC + 5]);
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 6);
        end;
      opSuperCallSpread:
        begin
          if not CreateListFromArrayLike(Self, Regs[Code[PC + 4]], List) then
            goto Unwind;
          Value := SuperCall(Regs[Code[PC + 2]], Regs[Code[PC + 3]], @List[0], Length(List));
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 5);
        end;
      opThrowIfNotHole:
        begin
          if Regs[Code[PC + 1]] <> JsHole then
          begin
            ThrowReferenceError('Super constructor may only be called once');
            goto Unwind;
          end;
          Inc(PC, 2);
        end;
      opReturn:
        begin
          ReturnValue := Regs[Code[PC + 1]];
          goto DoReturn;
        end;
      opReturnUndefined:
        begin
          ReturnValue := JsUndefined;
          goto DoReturn;
        end;
      opThrow:
        begin
          Throw(Regs[Code[PC + 1]]);
          goto Unwind;
        end;
      opThrowIfNullish:
        begin
          Value := Regs[Code[PC + 1]];
          if JsIsNullish(Value) then
          begin
            if Code[PC + 2] = NullishPropertyBase then
              ThrowTypeError('Cannot read properties of ' + ValueToPascal(Self, Value))
            else
              ThrowTypeError('Cannot destructure ''' + ValueToPascal(Self, Value) + ''' as it is ' +
                ValueToPascal(Self, Value) + '.');
            goto Unwind;
          end;
          Inc(PC, 3);
        end;
      opThrowIfNotObject:
        begin
          Value := Regs[Code[PC + 1]];
          if not JsIsObject(Value) then
          begin
            ThrowTypeError('Iterator result ' + ValueToPascal(Self, Value) + ' is not an object');
            goto Unwind;
          end;
          Inc(PC, 3);
        end;
      opGetIterator:
        begin
          Index := Code[PC + 1];
          Value := Regs[Code[PC + 2]];
          if (Code[PC + 3] = 0) and (IsPlainArrayIteration(Self, Value) or IsPlainTypedArrayIteration(Value)) then
          begin
            Regs[Index] := Value;
            Regs[Index + 1] := JsInteger(0);
          end
          else
          begin
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            if not GetIterator(Self, Value, Code[PC + 3] <> 0, Iterator) then
              goto Unwind;
            Frame := @FFrames^[FrameIndex];
            Regs[Index] := Iterator.Iterator;
            Regs[Index + 1] := Iterator.NextMethod;
          end;
          Inc(PC, 4);
        end;
      opIteratorNext:
        begin
          Index := Code[PC + 2];
          B := Regs[Index + 1];
          if JsIsInteger(B) then
          begin
            ArrayValue := TJsArray(JsAsObject(Regs[Index]));
            X := JsAsInteger(B);
            if (ArrayValue.ObjectClass = ocTypedArray) and TJsTypedArray(TJsObject(ArrayValue)).IsOutOfBounds then
            begin
              ThrowTypeError('Cannot perform %ArrayIteratorPrototype%.next on a detached ArrayBuffer');
              goto Unwind;
            end;
            if X < FastIterationLength(ArrayValue) then
            begin
              if (X < ArrayValue.ElementCount) and (ArrayValue.Elements^[X] <> JsHole) then
                Value := ArrayValue.Elements^[X]
              else
              begin
                Value := ArrayValue.Get(Self, JsInteger(X), Regs[Index]);
                if Value = JsException then
                  goto Unwind;
              end;
              Regs[Index + 1] := JsInteger(X + 1);
              Regs[Code[PC + 1]] := Value;
              Inc(PC, 4);
            end
            else
            begin
              Regs[Index + 1] := JsHole;
              Regs[Code[PC + 1]] := JsUndefined;
              PC := Code[PC + 3];
            end;
            Continue;
          end;
          if B = JsHole then
          begin
            Regs[Code[PC + 1]] := JsUndefined;
            PC := Code[PC + 3];
            Continue;
          end;
          Regs[Index + 1] := JsHole;
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          Outcome := Call(B, Regs[Index], nil, 0);
          Frame := @FFrames^[FrameIndex];
          if Outcome = JsException then
            goto Unwind;
          if not JsIsObject(Outcome) then
          begin
            ThrowTypeError('Iterator result ' + ValueToPascal(Self, Outcome) + ' is not an object');
            goto Unwind;
          end;
          Regs[Code[PC + 1]] := Outcome;
          Value := JsAsObject(Outcome).GetValue(Self, Atom(anDone));
          if Value = JsException then
            goto Unwind;
          if ToBoolean(Value) then
          begin
            Regs[Code[PC + 1]] := JsUndefined;
            PC := Code[PC + 3];
            Continue;
          end;
          Value := JsAsObject(Outcome).GetValue(Self, Atom(anValue));
          if Value = JsException then
            goto Unwind;
          Regs[Index + 1] := B;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opIteratorClose, opIteratorCloseQuiet:
        begin
          Index := Code[PC + 1];
          B := Regs[Index + 1];
          if (B <> JsHole) and not JsIsInteger(B) then
          begin
            Regs[Index + 1] := JsHole;
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            { A return completion (a generator's return()) closes as
              a normal exit does. }
            Equal := (Op = opIteratorCloseQuiet) and not (JsIsObject(Regs[Code[PC + 2]]) and
              (JsAsCell(Regs[Code[PC + 2]]) is TJsReturnCompletion));
            Equal := IteratorClose(Self, Regs[Index], Equal);
            Frame := @FFrames^[FrameIndex];
            if not Equal then
              goto Unwind;
          end;
          Inc(PC, 1 + OperandCounts[Op]);
        end;
      opDisposeCreate:
        begin
          Regs[Code[PC + 1]] := JsObjectValue(NewDisposableResources(Self));
          Inc(PC, 2);
        end;
      opDisposeAdd:
        begin
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          Equal := AddDisposableResource(Self, TJsDisposableResources(JsAsObject(Regs[Code[PC + 1]])),
            Regs[Code[PC + 2]], TJsDisposeHint(Code[PC + 3]));
          Frame := @FFrames^[FrameIndex];
          if not Equal then
            goto Unwind;
          Inc(PC, 4);
        end;
      opDisposeBegin:
        begin
          BeginDisposal(TJsDisposableResources(JsAsObject(Regs[Code[PC + 1]])));
          Inc(PC, 2);
        end;
      opDisposeStep:
        begin
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          Equal := DisposeStep(Self, TJsDisposableResources(JsAsObject(Regs[Code[PC + 2]])), Value);
          Frame := @FFrames^[FrameIndex];
          if Runtime.HasException then
            goto Unwind;
          if Equal then
          begin
            Regs[Code[PC + 1]] := Value;
            Inc(PC, 4);
          end
          else
            PC := Code[PC + 3];
        end;
      opDisposeCaught:
        begin
          Value := Regs[Code[PC + 2]];
          if not (JsIsObject(Value) and (JsAsCell(Value) is TJsReturnCompletion)) then
            RecordDisposalError(Self, TJsDisposableResources(JsAsObject(Regs[Code[PC + 1]])), Value);
          Inc(PC, 3);
        end;
      opDisposeFinish:
        begin
          if not FinishDisposal(Self, TJsDisposableResources(JsAsObject(Regs[Code[PC + 1]]))) then
            goto Unwind;
          Inc(PC, 2);
        end;
      opIteratorRest:
        begin
          Index := Code[PC + 2];
          ArrayValue := NewArray(0);
          Regs[Code[PC + 1]] := JsObjectValue(ArrayValue);
          B := Regs[Index + 1];
          if JsIsInteger(B) then
          begin
            Target := JsAsObject(Regs[Index]);
            X := JsAsInteger(B);
            while X < FastIterationLength(Target) do
            begin
              Value := Target.Get(Self, JsInteger(X), Regs[Index]);
              if Value = JsException then
                goto Unwind;
              ArrayValue.CreateDataProperty(Self, JsInteger(LongInt(ArrayValue.ArrayLength)), Value);
              Inc(X);
            end;
            Regs[Index + 1] := JsHole;
          end
          else if B <> JsHole then
          begin
            Iterator.Iterator := Regs[Index];
            Iterator.NextMethod := B;
            Iterator.Done := False;
            Regs[Index + 1] := JsHole;
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            while IteratorStep(Self, Iterator, Value) do
              ArrayValue.CreateDataProperty(Self, JsInteger(LongInt(ArrayValue.ArrayLength)), Value);
            Frame := @FFrames^[FrameIndex];
            if HasException then
              goto Unwind;
          end;
          Inc(PC, 3);
        end;
      opForInStart:
        begin
          Value := ForInStart(Regs[Code[PC + 2]]);
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 3);
        end;
      opForInNext:
        begin
          Comparison := ForInNext(TJsForInIterator(JsAsObject(Regs[Code[PC + 2]])), Value);
          if Comparison < 0 then
            goto Unwind;
          if Comparison = 0 then
            PC := Code[PC + 3]
          else
          begin
            Regs[Code[PC + 1]] := Value;
            Inc(PC, 4);
          end;
        end;
      opInitialYield:
        begin
          Suspension := Frame^.Suspension;
          Closure := TJsClosure(JsAsObject(Suspension.Callee));
          Value := Closure.GetValue(Self, PrototypeKey);
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          if JsIsObject(Value) then
            Suspension.SetPrototype(Self, JsAsObject(Value))
          else
            Suspension.SetPrototype(Self, GeneratorDefaultPrototype(Closure));
          SaveFrame(Suspension, Frame, PC + 1, PC, -1);
          Suspension.State := ssSuspendedStart;
          FStackTop := Frame^.SavedTop;
          Dec(FFrameCount);
          FExit := exSuspend;
          Result := JsUndefined;
          goto Finished;
        end;
      opYield, opAsyncGeneratorYield:
        begin
          Suspension := Frame^.Suspension;
          ReturnValue := Regs[Code[PC + 2]];
          SaveFrame(Suspension, Frame, PC + 3, PC, Code[PC + 1]);
          Suspension.State := ssSuspendedYield;
          FStackTop := Frame^.SavedTop;
          Dec(FFrameCount);
          FExit := exSuspend;
          Result := ReturnValue;
          goto Finished;
        end;
      opYieldDelegate:
        begin
          Suspension := Frame^.Suspension;
          if Suspension.IsAsyncGenerator then
          begin
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            case StepAsyncDelegate(FrameIndex, PC, Value) of
              dsException:
                goto Unwind;
              dsDone:
                begin
                  Frame := @FFrames^[FrameIndex];
                  Inc(PC, 3);
                  Continue;
                end;
            end;
            Frame := @FFrames^[FrameIndex];
            Suspension.State := ssSuspendedYield;
            FStackTop := Frame^.SavedTop;
            Dec(FFrameCount);
            FExit := exSuspend;
            Result := Value;
            goto Finished;
          end;
          Index := Code[PC + 2];
          Value := Regs[Code[PC + 1]];
          Comparison := Suspension.ResumeKind;
          Suspension.ResumeKind := ResumeNext;
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          case Comparison of
            ResumeNext:
              begin
                if JsIsInteger(Regs[Index + 1]) then
                begin
                  { A plain array iterated in place: use its iterator. }
                  if not GetIterator(Self, Regs[Index], False, Iterator) then
                    goto Unwind;
                  Regs[Index] := Iterator.Iterator;
                  Regs[Index + 1] := Iterator.NextMethod;
                end;
                Outcome := Call(Regs[Index + 1], Regs[Index], @Value, 1);
              end;
            ResumeThrow:
              begin
                Callee := GetMethod(Self, Regs[Index], Atom(anThrow));
                if Callee = JsException then
                  goto Unwind;
                if Callee = JsUndefined then
                begin
                  { Closing it first: its own error wins. }
                  if IteratorClose(Self, Regs[Index], False) then
                    ThrowTypeError('The iterator does not provide a ''throw'' method');
                  goto Unwind;
                end;
                Outcome := Call(Callee, Regs[Index], @Value, 1);
              end;
          else
            Callee := GetMethod(Self, Regs[Index], Atom(anReturn));
            if Callee = JsException then
              goto Unwind;
            if Callee = JsUndefined then
            begin
              Completion := TJsReturnCompletion.Create;
              Heap.Register(Completion, ckOther);
              Completion.Value := Value;
              Throw(JsCellValue(JsObjectBase, Completion));
              goto Unwind;
            end;
            Outcome := Call(Callee, Regs[Index], @Value, 1);
          end;
          Frame := @FFrames^[FrameIndex];
          if Outcome = JsException then
            goto Unwind;
          if not JsIsObject(Outcome) then
          begin
            ThrowTypeError('Iterator result ' + ValueToPascal(Self, Outcome) + ' is not an object');
            goto Unwind;
          end;
          Value := JsAsObject(Outcome).GetValue(Self, Atom(anDone));
          if Value = JsException then
            goto Unwind;
          if ToBoolean(Value) then
          begin
            Value := JsAsObject(Outcome).GetValue(Self, Atom(anValue));
            if Value = JsException then
              goto Unwind;
            if Comparison = ResumeReturn then
            begin
              Completion := TJsReturnCompletion.Create;
              Heap.Register(Completion, ckOther);
              Completion.Value := Value;
              Throw(JsCellValue(JsObjectBase, Completion));
              goto Unwind;
            end;
            Regs[Code[PC + 1]] := Value;
            Inc(PC, 3);
            Continue;
          end;
          { Yield the inner result as it is; resume here. }
          if Suspension.IsAsyncGenerator then
          begin
            Value := JsAsObject(Outcome).GetValue(Self, Atom(anValue));
            if Value = JsException then
              goto Unwind;
            Outcome := Value;
          end;
          SaveFrame(Suspension, Frame, PC, PC, Code[PC + 1]);
          Suspension.Delegating := True;
          Suspension.State := ssSuspendedYield;
          FStackTop := Frame^.SavedTop;
          Dec(FFrameCount);
          FExit := exSuspend;
          { A sync generator hands the inner result object on unchanged
            (its next() sees Delegating set and does not wrap it). }
          Result := Outcome;
          goto Finished;
        end;
      opAwait:
        begin
          Suspension := Frame^.Suspension;
          if Suspension = nil then
          begin
            ThrowError(ekSyntax, 'await is only valid in async functions');
            goto Unwind;
          end;
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          if not StartAwait(Suspension, Regs[Code[PC + 2]]) then
            goto Unwind;
          Frame := @FFrames^[FrameIndex];
          SaveFrame(Suspension, Frame, PC + 3, PC, Code[PC + 1]);
          Suspension.State := ssSuspendedYield;
          Suspension.Awaiting := True;
          FStackTop := Frame^.SavedTop;
          Dec(FFrameCount);
          FExit := exSuspend;
          Result := JsUndefined;
          goto Finished;
        end;
      opRethrowCompletion:
        begin
          Throw(Regs[Code[PC + 1]]);
          goto Unwind;
        end;
      opDebugger, opResumeKind, opReturnCompletion, opEnterWith, opLast:
        Inc(PC, 1 + OperandCounts[Op]);
      opLookupDynamic:
        begin
          Environment := Frame^.Environment;
          for Index := 1 to Code[PC + 2] do
            Environment := Environment.Parent;
          A := Environment.Slots^[Code[PC + 3]];
          if JsIsObject(A) then
          begin
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            Comparison := DynamicHas(JsAsObject(A), Constants[Code[PC + 4]], Code[PC + 5]);
            Frame := @FFrames^[FrameIndex];
            if Comparison < 0 then
              goto Unwind;
            if Comparison > 0 then
            begin
              { A with object's GetBindingValue: the property may have
                gone while its unscopables were looked at. }
              if Code[PC + 5] = 0 then
              begin
                Comparison := JsAsObject(A).HasProperty(Self, Constants[Code[PC + 4]]);
                Frame := @FFrames^[FrameIndex];
                if Comparison < 0 then
                  goto Unwind;
              end;
              if Comparison = 0 then
              begin
                if (CodeObject.Flags and CodeStrict) <> 0 then
                begin
                  ThrowNamingKey(Self, ekReference, '', Constants[Code[PC + 4]], ' is not defined');
                  goto Unwind;
                end;
                Value := JsUndefined;
              end
              else
                Value := JsAsObject(A).Get(Self, Constants[Code[PC + 4]], A);
              Frame := @FFrames^[FrameIndex];
              if Value = JsException then
                goto Unwind;
              Regs[Code[PC + 1]] := Value;
              if Code[PC + 6] >= 0 then
              begin
                if Code[PC + 5] = 0 then
                  Regs[Code[PC + 6]] := A
                else
                  Regs[Code[PC + 6]] := JsUndefined;
              end;
              PC := Code[PC + 7];
              Continue;
            end;
          end;
          Inc(PC, 8);
        end;
      opStoreDynamic:
        begin
          Environment := Frame^.Environment;
          for Index := 1 to Code[PC + 1] do
            Environment := Environment.Parent;
          A := Environment.Slots^[Code[PC + 2]];
          if JsIsObject(A) then
          begin
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            Comparison := DynamicHas(JsAsObject(A), Constants[Code[PC + 3]], Code[PC + 5]);
            Frame := @FFrames^[FrameIndex];
            if Comparison < 0 then
              goto Unwind;
            if Comparison > 0 then
            begin
              Comparison := JsAsObject(A).SetValue(Self, Constants[Code[PC + 3]], Regs[Code[PC + 4]], A);
              Frame := @FFrames^[FrameIndex];
              if Comparison < 0 then
                goto Unwind;
              if (Comparison = 0) and ((CodeObject.Flags and CodeStrict) <> 0) then
              begin
                ThrowTypeError('Cannot assign to read only property ''' + KeyToPascal(Self, Constants[Code[PC + 3]]) +
                  '''');
                goto Unwind;
              end;
              PC := Code[PC + 6];
              Continue;
            end;
          end;
          Inc(PC, 7);
        end;
      opResolveDynamic:
        begin
          Environment := Frame^.Environment;
          for Index := 1 to Code[PC + 2] do
            Environment := Environment.Parent;
          A := Environment.Slots^[Code[PC + 3]];
          if JsIsObject(A) then
          begin
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            Comparison := DynamicHas(JsAsObject(A), Constants[Code[PC + 4]], Code[PC + 5]);
            Frame := @FFrames^[FrameIndex];
            if Comparison < 0 then
              goto Unwind;
            if Comparison > 0 then
            begin
              Regs[Code[PC + 1]] := A;
              PC := Code[PC + 6];
              Continue;
            end;
          end;
          Inc(PC, 7);
        end;
      opGetBindingValue, opSetBindingValue:
        begin
          { GetBindingValue and SetMutableBinding of an object
            environment: the property may have gone since. }
          A := Regs[Code[PC + 1 + Ord(Op = opGetBindingValue)]];
          Key := Constants[Code[PC + 2 + Ord(Op = opGetBindingValue)]];
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          Comparison := JsAsObject(A).HasProperty(Self, Key);
          Frame := @FFrames^[FrameIndex];
          if Comparison < 0 then
            goto Unwind;
          if (Comparison = 0) and ((CodeObject.Flags and CodeStrict) <> 0) then
          begin
            ThrowNamingKey(Self, ekReference, '', Key, ' is not defined');
            goto Unwind;
          end;
          if Op = opGetBindingValue then
          begin
            if Comparison = 0 then
              Value := JsUndefined
            else
              Value := JsAsObject(A).Get(Self, Key, A);
            Frame := @FFrames^[FrameIndex];
            if Value = JsException then
              goto Unwind;
            Regs[Code[PC + 1]] := Value;
          end
          else
          begin
            Comparison := JsAsObject(A).SetValue(Self, Key, Regs[Code[PC + 3]], A);
            Frame := @FFrames^[FrameIndex];
            if Comparison < 0 then
              goto Unwind;
            if (Comparison = 0) and ((CodeObject.Flags and CodeStrict) <> 0) then
            begin
              ThrowTypeError('Cannot assign to read only property ''' + KeyToPascal(Self, Key) + '''');
              goto Unwind;
            end;
          end;
          Inc(PC, 4);
        end;
      opDeleteDynamic:
        begin
          Environment := Frame^.Environment;
          for Index := 1 to Code[PC + 2] do
            Environment := Environment.Parent;
          A := Environment.Slots^[Code[PC + 3]];
          if JsIsObject(A) then
          begin
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            Comparison := DynamicHas(JsAsObject(A), Constants[Code[PC + 4]], Code[PC + 5]);
            Frame := @FFrames^[FrameIndex];
            if Comparison < 0 then
              goto Unwind;
            if Comparison > 0 then
            begin
              Comparison := JsAsObject(A).DeleteProperty(Self, Constants[Code[PC + 4]]);
              Frame := @FFrames^[FrameIndex];
              if Comparison < 0 then
                goto Unwind;
              Regs[Code[PC + 1]] := JsBoolean(Comparison > 0);
              PC := Code[PC + 6];
              Continue;
            end;
          end;
          Inc(PC, 7);
        end;
      opToObject:
        begin
          Value := Regs[Code[PC + 2]];
          if not JsIsObject(Value) then
          begin
            if JsIsNullish(Value) then
            begin
              ThrowTypeError('Cannot convert undefined or null to object');
              goto Unwind;
            end;
            Value := ToObject(Self, Value);
          end;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 3);
        end;
      opDeclareEvalVar:
        begin
          Environment := Frame^.Environment;
          for Index := 1 to Code[PC + 1] do
            Environment := Environment.Parent;
          A := Environment.Slots^[Code[PC + 2]];
          if not JsIsObject(A) then
          begin
            A := JsObjectValue(NewObject(nil));
            Environment.Slots^[Code[PC + 2]] := A;
          end;
          Key := Constants[Code[PC + 3]];
          if Code[PC + 4] >= 0 then
            JsAsObject(A).DefineData(Self, Key, Regs[Code[PC + 4]], PropertyDefault)
          else if JsAsObject(A).Shape.Find(Key, Flags) < 0 then
            JsAsObject(A).DefineData(Self, Key, JsUndefined, PropertyDefault);
          Inc(PC, 5);
        end;
      opDirectEval, opTailDirectEval:
        begin
          Index := Code[PC + 2];
          Callee := Regs[Index];
          Count := Code[PC + 3];
          if (Op = opTailDirectEval) and JsIsObject(Callee) and IsClosure(JsAsObject(Callee)) and
            ReplaceFrameWithCall(Frame, TJsClosure(JsAsObject(Callee)), Index, Count) then
          begin
            FrameIndex := FFrameCount - 1;
            goto ReloadFrame;
          end;
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          { A negative count: the arguments are spread from an array. }
          if Count < 0 then
          begin
            if not CreateListFromArrayLike(Self, Regs[-1 - Count], List) then
              goto Unwind;
            Frame := @FFrames^[FrameIndex];
            Count := Length(List);
            SetLength(List, Count + 1);
          end
          else
          begin
            SetLength(List, Count + 1);
            if Count > 0 then
              Move(Regs[Index + 2], List[0], Count * SizeOf(TJsValue));
          end;
          if (Callee = JsObjectValue(Intrinsics[inEval])) and Assigned(JsDirectEvalHook) then
          begin
            if Count = 0 then
              Value := JsUndefined
            else
            begin
              Value := GetCodeForEval(List[0]);
              if Value = JsUndefined then
                Value := List[0]
              else
                Value := JsDirectEvalHook(Self, Value, not JsIsString(List[0]),
                  CodeObject.EvalChains[Code[PC + 4]], CodeObject, Frame^.Environment, Regs[-1]);
            end;
          end
          else
            Value := Call(Callee, Regs[Index + 1], @List[0], Count);
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 5);
        end;
      opMapArguments:
        begin
          Value := Regs[Code[PC + 1]];
          if JsIsObject(Value) and (JsAsObject(Value) is TJsMappedArguments) then
            MapArguments(TJsMappedArguments(JsAsObject(Value)), Frame^.Environment, CodeObject.ParameterSlots,
              Frame^.ArgumentCount);
          Inc(PC, 2);
        end;
      opGetImport:
        begin
          Binding := @TJsModule(CodeObject.Module).ImportBindings[Code[PC + 2]];
          if Binding^.Environment = nil then
            Value := Binding^.Value
          else
          begin
            Value := Binding^.Environment.Slots^[Binding^.Slot];
            if Value = JsHole then
            begin
              ThrowReferenceError('Cannot access ''' + ValueToPascal(Self, Constants[Code[PC + 3]]) +
                ''' before initialization');
              goto Unwind;
            end;
          end;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opImportCall:
        begin
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          if Code[PC + 3] >= 0 then
            B := Regs[Code[PC + 3]]
          else
            B := JsUndefined;
          if Assigned(JsDynamicImportHook) then
            Value := JsDynamicImportHook(Self, CodeObject, Regs[Code[PC + 2]], B)
          else
            Value := ThrowTypeError('import() is not available');
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
      opImportMeta:
        begin
          Module := TJsModule(CodeObject.Module);
          if Module.Meta = nil then
          begin
            FStackTop := Frame^.Base + CodeObject.RegisterCount;
            if Assigned(JsImportMetaHook) then
              Module.Meta := JsImportMetaHook(Self, Module);
            if Module.Meta = nil then
              Module.Meta := NewObject(nil);
            Frame := @FFrames^[FrameIndex];
          end;
          Regs[Code[PC + 1]] := JsObjectValue(Module.Meta);
          Inc(PC, 2);
        end;
      opRegExp:
        begin
          FStackTop := Frame^.Base + CodeObject.RegisterCount;
          List := nil;
          SetLength(List, 2);
          List[0] := Constants[Code[PC + 2]];
          List[1] := Constants[Code[PC + 3]];
          Value := Construct(JsObjectValue(Intrinsics[inRegExp]), @List[0], 2, JsObjectValue(Intrinsics[inRegExp]));
          Frame := @FFrames^[FrameIndex];
          if Value = JsException then
            goto Unwind;
          Regs[Code[PC + 1]] := Value;
          Inc(PC, 4);
        end;
    else
      ThrowError(ekInternal, 'Unknown opcode ' + IntToStr(Ord(Op)));
      goto Unwind;
    end;
  end;

DoReturn:
  Frame := @FFrames^[FrameIndex];
  if ((Frame^.Flags and FrameConstruct) <> 0) and not JsIsObject(ReturnValue) then
  begin
    if (Frame^.Code.Flags and CodeDerivedConstructor) <> 0 then
    begin
      { [[Construct]]'s errors, after the body: none of the body's
        handlers take them. A hole: this, never initialised. }
      if ReturnValue = JsHole then
      begin
        ConstructErrorRealm(FrameIndex).ThrowReferenceError(
          'Must call super constructor in derived class before accessing ''this'' or returning from derived constructor');
        Frame^.PC := -1;
        goto Unwind;
      end;
      if ReturnValue <> JsUndefined then
      begin
        ConstructErrorRealm(FrameIndex).ThrowTypeError('Derived constructors may only return object or undefined');
        Frame^.PC := -1;
        goto Unwind;
      end;
    end
    else
      ReturnValue := FStack[Frame^.Base - 1];
  end;
  if Frame^.Suspension <> nil then
    Frame^.Suspension.State := ssCompleted;
  FStackTop := Frame^.SavedTop;
  Dec(FFrameCount);
  if (Frame^.Flags and FrameBase) <> 0 then
  begin
    FExit := exReturn;
    Result := ReturnValue;
    goto Finished;
  end;
  FStack[Frame^.ReturnRegister] := ReturnValue;
  FrameIndex := FFrameCount - 1;
  goto ReloadFrame;

Unwind:
  while True do
  begin
    Frame := @FFrames^[FrameIndex];
    Value := Runtime.Exception;
    IsReturnCompletion := JsIsObject(Value) and (JsAsCell(Value) is TJsReturnCompletion);
    if not Runtime.Terminating then
    begin
      Handler := FindHandler(Frame, IsReturnCompletion);
      if Handler >= 0 then
      begin
        CodeObject := Frame^.Code;
        while Frame^.EnvironmentDepth > CodeObject.Handlers[Handler].EnvironmentDepth do
        begin
          Frame^.Environment := Frame^.Environment.Parent;
          Dec(Frame^.EnvironmentDepth);
        end;
        Code := @CodeObject.Instructions[0];
        Regs := @FStack[Frame^.Base];
        Constants := @CodeObject.Constants[0];
        FStackTop := Frame^.Base + CodeObject.RegisterCount;
        Regs[CodeObject.Handlers[Handler].Register] := Runtime.TakeException;
        PC := CodeObject.Handlers[Handler].HandlerPC;
        goto DispatchLoop;
      end;
      if IsReturnCompletion then
      begin
        { A return that went through every finally block. }
        ReturnValue := TJsReturnCompletion(JsAsCell(Value)).Value;
        Runtime.TakeException;
        goto DoReturn;
      end;
    end;
    if Frame^.Suspension <> nil then
      Frame^.Suspension.State := ssCompleted;
    FStackTop := Frame^.SavedTop;
    Dec(FFrameCount);
    if (Frame^.Flags and FrameBase) <> 0 then
    begin
      FExit := exReturn;
      Result := JsException;
      goto Finished;
    end;
    FrameIndex := FFrameCount - 1;
    { The caller stands after its call instruction: look inside it. }
    Dec(FFrames^[FrameIndex].PC);
  end;

Finished:
  Dec(FRunDepth);
end;

initialization
  NoteCodeShapingUnit('Js.Interpreter', {$I %DATE%} + ' ' + {$I %TIME%});
end.
