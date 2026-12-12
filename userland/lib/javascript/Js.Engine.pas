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
  The embedding API: an engine with one realm, for programs and
  libraries (libweb's DOM bindings).

    Engine := TJsEngine.Create;
    Engine.DefineFunction(Engine.GlobalObject, 'print', @Print, 1);
    Value := Engine.Evaluate('1 + 2', 'example.js');   // EJsError if it throws
    Engine.RunJobs;                                     // promise reactions

  Values handed to the host are only safe while no JavaScript runs:
  the collector may run at any call into the engine. A value kept
  longer is protected (Protect returns a handle for Unprotect).

  Host objects: DefineClass makes a constructor and prototype whose
  instances are TJsHostObject, carrying a Pascal object (NativeData)
  that the class's finalizer is given when the instance is collected,
  and a Trace callback through which the host keeps JavaScript values
  alive (event listeners of a DOM node).

  Native callbacks get the realm, this, the arguments and the function
  object; they return a value, or JsException after R.Throw* (never a
  Pascal exception).

  MemoryLimit (bytes, 0 for none) and Interrupt (from any thread) stop
  a script with an uncatchable InternalError.

  Binary data without copies: NewArrayBuffer makes a zeroed buffer the
  host fills through BufferSourceData (which also gives the bytes of a
  typed array or DataView); NewExternalArrayBuffer wraps memory the
  host owns, calling its free procedure when the buffer dies or is
  detached; DetachArrayBuffer takes a buffer's bytes away (transfer).
  A data pointer is valid until JavaScript next runs (a resizable
  buffer may move). The element kinds (taUint8...) are in
  Js.ArrayBuffers; native callbacks, which have only the realm, use its
  NewArrayBuffer and Js.Builtins.TypedArrays.NewTypedArray directly.
}
unit Js.Engine;

{$mode objfpc}{$H+}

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
  Js.Lexer,
  Js.Ast,
  Js.Compiler,
  Js.PreparedScripts,
  Js.CodeSerialization,
  Js.SharedScripts,
  Js.Inspect,
  Js.Interpreter,
  Js.ArrayBuffers,
  Js.ModuleRecords,
  Js.Modules,
  Js.Promises,
  Js.Intrinsics,
  Js.LazyMembers;

type
  TJsValue = Js.Values.TJsValue;
  TJsObject = Js.Objects.TJsObject;
  TJsRealm = Js.Objects.TJsRealm;
  TJsNativeCallback = Js.Functions.TJsNativeCallback;
  TJsNativeMethod = Js.Functions.TJsNativeMethod;
  TJsNativeFunction = Js.Functions.TJsNativeFunction;
  TJsTypedArrayKind = Js.ArrayBuffers.TJsTypedArrayKind;
  TJsBufferFreeProc = Js.ArrayBuffers.TJsBufferFreeProc;
  TJsModuleFetch = Js.Modules.TJsModuleFetch;
  TJsModuleResolver = Js.Modules.TJsModuleResolver;
  TJsModuleFetcher = Js.Modules.TJsModuleFetcher;
  TJsModuleMetaHook = Js.Modules.TJsModuleMetaHook;

  { An uncaught JavaScript exception (or a syntax error), as text. }
  EJsError = Js.Runtime.EJsError;

  TJsEngineOptions = record
    { Values in the register stack (8 bytes each). }
    StackCapacity: Integer;
    { The deepest call nesting. }
    MaximumFrames: Integer;
    { Bytes; 0: no limit. }
    MemoryLimit: Int64;
    { Collections start once this much is allocated. }
    InitialHeapThreshold: Int64;
  end;

  TJsHostClass = class;

  { What the collector has done (times in milliseconds). }
  TJsCollectorStatistics = record
    Collections: Integer;
    LongestPause: Double;
    TotalPause: Double;
    MarkTime: Double;
    SweepTime: Double;
  end;

  TJsHostFinalizer = procedure(HostClass: TJsHostClass; NativeData: Pointer) of object;
  TJsHostTracer = procedure(HostClass: TJsHostClass; NativeData: Pointer; Tracer: TJsTracer) of object;

  { An object of a host class. }
  TJsHostObject = class(TJsObject)
  public
    HostClass: TJsHostClass;
    NativeData: Pointer;
    destructor Destroy; override;
    procedure Trace(Tracer: TJsTracer); override;
  end;

  TJsHostClass = class
  public
    Name: string;
    Prototype: TJsObject;
    Constructor_: TJsNativeFunction;
    Finalizer: TJsHostFinalizer;
    Tracer: TJsHostTracer;
    { An instance with the class's prototype and the native data. }
    function CreateInstance(R: TJsRealm; NativeData: Pointer): TJsHostObject;
    { The native data of This when it is an instance of the class, else
      nil. }
    function DataOf(Value: TJsValue): Pointer;
  end;

  TJsEngine = class
  private
    FRuntime: TJsRuntime;
    FRealm: TJsInterpreterRealm;
    FRoots: TJsValueList;
    { Scripts kept for the code cache (KeepScriptCode). }
    FKeptCodes: array of TJsCode;
    FFreeRoots: array of Integer;
    FHostClasses: array of TJsHostClass;
    FOwnsRuntime: Boolean;
    FParent: TJsEngine;
    FChildren: array of TJsEngine;
    FDetached: Boolean;
    FRuntimeGone: Boolean;
    { Realms and host classes of sharing engines freed early, freed
      after the runtime. }
    FOrphans: array of TObject;
    procedure AdoptOrphan(Child: TJsEngine);
    function EvaluateCode(const Source, FileName: string; Builtin: Boolean): TJsValue;
    function RunCompiled(Code: TJsCode): TJsValue;
    function CompileReporting(const Source: UnicodeString; const FileName: string;
      SharedText: Boolean): TJsCode;
    procedure MarkRoots(Tracer: TJsTracer);
    function KeepScriptCode(Code: TJsCode): Integer;
    procedure RaiseException;
    { Raises EJsError when the realm cannot be entered (detached, with
      nothing running in it). }
    procedure CheckEnterable;
    function GetMemoryLimit: Int64;
    procedure SetMemoryLimit(Value: Int64);
    procedure FinishCall;
    function GetModuleResolver: TJsModuleResolver;
    procedure SetModuleResolver(Value: TJsModuleResolver);
    function GetModuleFetcher: TJsModuleFetcher;
    procedure SetModuleFetcher(Value: TJsModuleFetcher);
    function GetModuleMetaHook: TJsModuleMetaHook;
    procedure SetModuleMetaHook(Value: TJsModuleMetaHook);
  public
    constructor Create;
    constructor Create(const Options: TJsEngineOptions);
    { Another realm in Parent's runtime (an iframe's window): objects and
      functions pass freely between the two, and each function runs in
      the realm it was made in. Free it after Parent; its objects live
      until Parent's runtime goes. }
    constructor CreateSharing(Parent: TJsEngine; const Options: TJsEngineOptions);
    destructor Destroy; override;
    { A sharing engine's realm is no longer used (its window closed): its
      roots stop being marked once nothing runs in it (a script that
      closed its own window finishes first), so what nothing else holds
      is collected; its functions still reachable run in their callers'
      realms, and calls, scripts and modules can no longer start in it
      (they throw; jobs queued for it are dropped). }
    procedure Detach;
    { A detached engine's host classes (prototypes, constructors) and
      realm, for the host to mark while objects of it are reachable. }
    procedure MarkDetached(Tracer: TJsTracer);
    property Detached: Boolean read FDetached;
    class function DefaultOptions: TJsEngineOptions;

    { Runs a script; raises EJsError when it throws. }
    function Evaluate(const Source: string; const FileName: string = '<eval>'): TJsValue;
    { The same for an embedder's built-ins written in JavaScript: their
      functions read as native code. }
    function EvaluateBuiltin(const Source: string; const FileName: string): TJsValue;
    { The same for built-ins whose Source lives for the process and is
      shared by every engine evaluating it (each realm keeps a reference,
      not a copy, and no heap counts the text). The code is compiled once
      per runtime and run in every realm of it (Js.SharedScripts). }
    function EvaluateSharedBuiltin(const Source: UnicodeString; const FileName: string): TJsValue;
    { Runs a script parsed beforehand (on another thread: Js.PreparedScripts),
      compiling its tree; one that did not parse is compiled from its text,
      which raises its SyntaxError as Evaluate does. }
    function EvaluatePrepared(Prepared: TJsPreparedScript; const FileName: string): TJsValue;
    { The code cache: the bytes of a script kept by EvaluatePrepared
      (KeepCode), with the functions it compiled since; False when it
      cannot be written (Js.CodeSerialization). ReleaseKeptScript lets
      the code go. }
    function SerializeKeptScript(Handle: Integer; out Bytes: TBytes; out CompiledCount: Integer): Boolean;
    procedure ReleaseKeptScript(Handle: Integer);
    { False and the error's text when it throws or does not parse. }
    function TryEvaluate(const Source, FileName: string; out Value: TJsValue; out ErrorText: string): Boolean;
    function Call(F, This: TJsValue; const Args: array of TJsValue): TJsValue;
    function Construct(F: TJsValue; const Args: array of TJsValue): TJsValue;
    { Runs the job queue (promise reactions) until it is empty. }
    procedure RunJobs;
    function PendingJobs: Integer;
    { The reasons of the promises rejected with no handler since the last
      call (HTML's "notify about rejected promises" reports them). }
    function TakeUnhandledRejections: TJsValueList;
    { The same, with the promises themselves (Promises[I] was rejected
      with Result[I]). }
    function TakeUnhandledRejectedPromises(out Promises: TJsValueList): TJsValueList;
    { Rejected promises that got their first handler after leaving the
      unhandled list (each once), for HTML's rejectionhandled event. }
    function TakeLateHandledRejections: TJsValueList;
    { A promise's [[PromiseIsHandled]]; False for anything else. }
    function PromiseIsHandled(const Value: TJsValue): Boolean;

    function GlobalObject: TJsObject;
    function NewObject: TJsObject;
    function NewArray(const Values: array of TJsValue): TJsValue;
    function NewString(const Text: string): TJsValue;
    function NewNumber(Value: Double): TJsValue;
    function GetProperty(Target: TJsValue; const Name: string): TJsValue;
    procedure SetProperty(Target: TJsValue; const Name: string; Value: TJsValue);
    { ToString of the value, as UTF-8 (raises EJsError if that throws). }
    function ToText(Value: TJsValue): string;
    function ToNumber(Value: TJsValue): Double;
    { How the shell prints a value. }
    function Inspect(Value: TJsValue): string;
    { An uncaught exception's text: its stack, or what it converts to. }
    function ErrorText(Value: TJsValue): string;

    function DefineFunction(Target: TJsObject; const Name: string; Callback: TJsNativeCallback;
      Length: Integer; Magic: Integer = 0): TJsNativeFunction;
    function DefineMethod(Target: TJsObject; const Name: string; Method: TJsNativeMethod;
      Length: Integer): TJsNativeFunction;
    procedure DefineValue(Target: TJsObject; const Name: string; Value: TJsValue);

    { Binary data. A zeroed ArrayBuffer of ByteLength bytes (EJsError
      RangeError when it cannot be had). }
    function NewArrayBuffer(ByteLength: SizeInt): TJsValue;
    { An ArrayBuffer holding a copy of the bytes. }
    function NewArrayBufferFrom(Data: Pointer; ByteLength: SizeInt): TJsValue;
    { An ArrayBuffer on the host's memory, no copy; FreeProc (nil: none)
      is called with Context when the buffer dies or is detached. }
    function NewExternalArrayBuffer(Data: Pointer; ByteLength: SizeInt; FreeProc: TJsBufferFreeProc;
      Context: Pointer): TJsValue;
    { A typed array viewing Buffer (Length < 0: to the end, tracking a
      resizable buffer); raises EJsError on bad offsets. }
    function NewTypedArray(Kind: TJsTypedArrayKind; Buffer: TJsValue; ByteOffset: SizeInt;
      Length: SizeInt = -1): TJsValue;
    { A new Uint8Array with a copy of the bytes. }
    function NewUint8Array(Data: Pointer; ByteLength: SizeInt): TJsValue;
    { The bytes of an ArrayBuffer, SharedArrayBuffer, typed array or
      DataView (views: their window); False for anything else or a
      detached one. }
    function BufferSourceData(Value: TJsValue; out Data: PByte; out ByteLength: SizeInt): Boolean;
    { Detaches an ArrayBuffer and gives the caller its bytes (free them
      with FreeMem); False when Value is not an attached ArrayBuffer. }
    function DetachArrayBuffer(Value: TJsValue; out Data: Pointer; out ByteLength: SizeInt): Boolean;
    function IsArrayBuffer(Value: TJsValue): Boolean;
    function IsTypedArray(Value: TJsValue): Boolean;

    { ES modules. Runs Source as the module Key: its imports are
      resolved and fetched through ModuleResolver and ModuleFetcher,
      then it is linked and evaluated in the job queue (run here).
      Returns the promise of its evaluation (still pending when a fetch
      or a top-level await has not finished); raises EJsError for a
      syntax error or when the evaluation failed already. }
    function EvaluateModule(const Source, Key: string): TJsValue;
    { The same, but never raising: the promise of the evaluation, rejected
      with the syntax error when Source does not parse (a host settles
      its script's events from it). }
    function StartModule(const Source, Key: string): TJsValue; overload;
    { The same; Started settles once the evaluation started (the graph
      loaded and the module's synchronous part ran), rejected when it
      could not; a top-level await does not hold it. }
    function StartModule(const Source, Key: string; out Started: TJsValue): TJsValue; overload;
    { import(Specifier) as from the module ReferrerKey: a promise for the
      namespace (settled by RunJobs once the graph is fetched). }
    function ImportModule(const Specifier: string; const ReferrerKey: string = ''): TJsValue;
    { The namespace of the module loaded as Key (undefined: none). }
    function ModuleNamespace(const Key: string): TJsValue;

    { A class: a constructor named Name on the global object (Callback
      handles new; nil makes it not constructible from scripts). }
    function DefineClass(const Name: string; Callback: TJsNativeCallback; Length: Integer;
      Parent: TJsHostClass = nil): TJsHostClass;

    { Keeps a value alive until Unprotect(Handle). }
    function Protect(Value: TJsValue): Integer;
    procedure Unprotect(Handle: Integer);
    function Protected(Handle: Integer): TJsValue;

    { Stops the running script at its next safe point (any thread). }
    procedure Interrupt;
    procedure CollectGarbage;
    function HeapBytes: Int64;
    function PeakHeapBytes: Int64;
    function CollectorStatistics: TJsCollectorStatistics;

    property Runtime: TJsRuntime read FRuntime;
    property Realm: TJsInterpreterRealm read FRealm;
    property MemoryLimit: Int64 read GetMemoryLimit write SetMemoryLimit;
    { Specifier and referrer key to module key (default: "./" and "../"
      against the referrer's directory, others as they are). }
    property ModuleResolver: TJsModuleResolver read GetModuleResolver write SetModuleResolver;
    { Fetches a module's source: calls Fetch.Succeed or Fetch.Fail, now
      or later. }
    property ModuleFetcher: TJsModuleFetcher read GetModuleFetcher write SetModuleFetcher;
    { Adds to import.meta (url and resolve are there already). }
    property ModuleMetaHook: TJsModuleMetaHook read GetModuleMetaHook write SetModuleMetaHook;
  end;

implementation

uses
  Math
  { On FreePascalOS (LINUX is undefined there) the kernel's clock and
    the time zone database; the host tests keep the runtime's. }
  {$ifndef LINUX}, Js.SystemClock{$endif};

{ TJsHostObject }

destructor TJsHostObject.Destroy;
begin
  if (HostClass <> nil) and Assigned(HostClass.Finalizer) then
    HostClass.Finalizer(HostClass, NativeData);
  inherited Destroy;
end;

procedure TJsHostObject.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  if (HostClass <> nil) and Assigned(HostClass.Tracer) then
    HostClass.Tracer(HostClass, NativeData, Tracer);
end;

{ TJsHostClass }

function TJsHostClass.CreateInstance(R: TJsRealm; NativeData: Pointer): TJsHostObject;
begin
  Result := TJsHostObject(R.NewObjectOfClass(TJsHostObject, Prototype, ocHost));
  Result.HostClass := Self;
  Result.NativeData := NativeData;
end;

function TJsHostClass.DataOf(Value: TJsValue): Pointer;
var
  Target: TJsObject;
  HostClass: TJsHostClass;
  Walk: TJsObject;
begin
  Result := nil;
  if not JsIsObject(Value) then
    Exit;
  Target := JsAsObject(Value);
  if not (Target is TJsHostObject) then
    Exit;
  HostClass := TJsHostObject(Target).HostClass;
  { An instance of a subclass is one of the class too. }
  Walk := HostClass.Prototype;
  while Walk <> nil do
  begin
    if Walk = Prototype then
      Exit(TJsHostObject(Target).NativeData);
    Walk := Walk.Proto;
  end;
end;

{ TJsEngine }

class function TJsEngine.DefaultOptions: TJsEngineOptions;
begin
  Result.StackCapacity := DefaultStackCapacity;
  Result.MaximumFrames := DefaultMaximumFrames;
  Result.MemoryLimit := 0;
  Result.InitialHeapThreshold := 4 * 1024 * 1024;
end;

constructor TJsEngine.Create;
begin
  Create(DefaultOptions);
end;

constructor TJsEngine.Create(const Options: TJsEngineOptions);
begin
  inherited Create;
  { JavaScript arithmetic gives NaN and infinities, never traps. }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  FRuntime := TJsRuntime.Create;
  FOwnsRuntime := True;
  FRuntime.Heap.MinimumThreshold := Options.InitialHeapThreshold;
  FRuntime.Heap.Threshold := Options.InitialHeapThreshold;
  FRuntime.Heap.MemoryLimit := Options.MemoryLimit;
  FRealm := TJsInterpreterRealm.Create(FRuntime, Options.StackCapacity, Options.MaximumFrames);
  FRuntime.Heap.AddRootProvider(@MarkRoots);
  CreateIntrinsics(FRealm);
end;

constructor TJsEngine.CreateSharing(Parent: TJsEngine; const Options: TJsEngineOptions);
begin
  inherited Create;
  { The runtime's owner keeps the list (nested frames included). }
  while Parent.FParent <> nil do
    Parent := Parent.FParent;
  FRuntime := Parent.FRuntime;
  FParent := Parent;
  SetLength(Parent.FChildren, Length(Parent.FChildren) + 1);
  Parent.FChildren[High(Parent.FChildren)] := Self;
  FRealm := TJsInterpreterRealm.Create(FRuntime, Options.StackCapacity, Options.MaximumFrames);
  FRuntime.Heap.AddRootProvider(@MarkRoots);
  CreateIntrinsics(FRealm);
end;

procedure TJsEngine.Detach;
begin
  if FDetached or FOwnsRuntime then
    Exit;
  FDetached := True;
  FRealm.Detach;
end;

procedure TJsEngine.MarkDetached(Tracer: TJsTracer);
var
  Index: Integer;
begin
  for Index := 0 to High(FHostClasses) do
  begin
    Tracer.MarkCell(FHostClasses[Index].Prototype);
    Tracer.MarkCell(FHostClasses[Index].Constructor_);
  end;
  FRealm.TraceDetached(Tracer);
end;

destructor TJsEngine.Destroy;
var
  Index: Integer;
begin
  if FOwnsRuntime then
  begin
    FRealm.Free;
    FRuntime.Free;
    { The sharing engines' cells went with the runtime. }
    for Index := 0 to High(FChildren) do
    begin
      FChildren[Index].FRuntimeGone := True;
      FChildren[Index].FRealm.HeapGone := True;
      FChildren[Index].FParent := nil;
    end;
  end
  else
  begin
    if not FRuntimeGone then
    begin
      { Freed before its parent: the cells stay in the runtime, so the
        realm and host classes they point to must too. }
      Detach;
      FRuntime.Heap.RemoveRootProvider(@MarkRoots);
      if FParent <> nil then
        FParent.AdoptOrphan(Self);
      FRealm := nil;
      FHostClasses := nil;
    end;
    FRealm.Free;
  end;
  for Index := 0 to High(FHostClasses) do
    FHostClasses[Index].Free;
  for Index := 0 to High(FOrphans) do
  begin
    if FOrphans[Index] is TJsRealm then
      TJsRealm(FOrphans[Index]).HeapGone := True;
    FOrphans[Index].Free;
  end;
  inherited Destroy;
end;

procedure TJsEngine.AdoptOrphan(Child: TJsEngine);
var
  Index: Integer;
begin
  SetLength(FOrphans, Length(FOrphans) + 1);
  FOrphans[High(FOrphans)] := Child.FRealm;
  for Index := 0 to High(Child.FHostClasses) do
  begin
    SetLength(FOrphans, Length(FOrphans) + 1);
    FOrphans[High(FOrphans)] := Child.FHostClasses[Index];
  end;
  for Index := 0 to High(FChildren) do
    if FChildren[Index] = Child then
    begin
      FChildren[Index] := FChildren[High(FChildren)];
      SetLength(FChildren, High(FChildren));
      Break;
    end;
end;

procedure TJsEngine.MarkRoots(Tracer: TJsTracer);
var
  Index: Integer;
begin
  { A detached engine's roots go once nothing runs in its realm. }
  if FDetached and not FRealm.IsRunning then
    Exit;
  if Length(FRoots) > 0 then
    Tracer.MarkValues(@FRoots[0], Length(FRoots));
  for Index := 0 to High(FKeptCodes) do
    Tracer.MarkCell(FKeptCodes[Index]);
  for Index := 0 to High(FHostClasses) do
  begin
    Tracer.MarkCell(FHostClasses[Index].Prototype);
    Tracer.MarkCell(FHostClasses[Index].Constructor_);
  end;
end;

function TJsEngine.ErrorText(Value: TJsValue): string;
var
  Stack, Converted: TJsValue;
begin
  if JsIsObject(Value) then
  begin
    Stack := JsAsObject(Value).GetValue(FRealm, FRealm.Atom(anStack));
    if Stack = JsException then
      FRuntime.TakeException
    else if JsIsString(Stack) then
      Exit(StringToUtf8(FRealm.Heap, JsAsString(Stack)));
  end;
  if JsIsObject(Value) and (JsAsObject(Value).ObjectClass = ocError) then
  begin
    Converted := ToStringValue(FRealm, Value);
    if Converted <> JsException then
      Exit(StringToUtf8(FRealm.Heap, JsAsString(Converted)));
    FRuntime.TakeException;
  end;
  Result := 'Uncaught ' + InspectNested(FRealm, Value);
end;

procedure TJsEngine.CheckEnterable;
var
  Error: EJsError;
begin
  if FRealm.CanEnter then
    Exit;
  Error := EJsError.Create('Error: the realm was detached: its window is closed');
  Error.ErrorName := 'Error';
  Error.StackText := Error.Message;
  raise Error;
end;

procedure TJsEngine.FinishCall;
begin
  FRuntime.Terminating := False;
end;

procedure TJsEngine.RaiseException;
var
  Terminating: Boolean;
  Thrown, Name: TJsValue;
  Error: EJsError;
  Text: string;
begin
  Terminating := FRuntime.Terminating;
  Thrown := FRuntime.TakeException;
  FinishCall;
  Text := ErrorText(Thrown);
  Error := EJsError.Create(Text);
  Error.WasTerminating := Terminating;
  Error.StackText := Text;
  Error.HasThrown := True;
  Error.Thrown := Thrown;
  if JsIsObject(Thrown) then
  begin
    Name := JsAsObject(Thrown).GetValue(FRealm, FRealm.Atom(anName));
    if JsIsString(Name) then
      Error.ErrorName := StringToUtf8(FRealm.Heap, JsAsString(Name))
    else if Name = JsException then
      FRuntime.TakeException;
  end;
  raise Error;
end;

function TJsEngine.Evaluate(const Source: string; const FileName: string): TJsValue;
begin
  Result := EvaluateCode(Source, FileName, False);
end;

function TJsEngine.EvaluateBuiltin(const Source: string; const FileName: string): TJsValue;
begin
  Result := EvaluateCode(Source, FileName, True);
end;

function TJsEngine.EvaluateSharedBuiltin(const Source: UnicodeString; const FileName: string): TJsValue;
var
  Code: TJsCode;
begin
  CheckEnterable;
  Code := SharedScriptsOf(FRuntime).Find(Source, FileName);
  if Code = nil then
  begin
    Code := CompileReporting(Source, FileName, True);
    if Code.Source <> nil then
      Code.Source.Builtin := True;
    SharedScriptsOf(FRuntime).Add(Source, FileName, Code);
  end;
  Result := RunCompiled(Code);
end;

function TJsEngine.EvaluateCode(const Source, FileName: string; Builtin: Boolean): TJsValue;
var
  Code: TJsCode;
begin
  CheckEnterable;
  Code := CompileReporting(UTF8Decode(Source), FileName, False);
  if Builtin and (Code.Source <> nil) then
    Code.Source.Builtin := True;
  Result := RunCompiled(Code);
end;

function TJsEngine.EvaluatePrepared(Prepared: TJsPreparedScript; const FileName: string): TJsValue;
var
  Program_: TJsNode;
  Code: TJsCode;
  Count: Integer;
begin
  CheckEnterable;
  Code := nil;
  if Length(Prepared.CachedCode) > 0 then
  begin
    Prepared.Decode;
    Code := DeserializeScriptCode(FRealm, Prepared.CachedCode, Prepared.Source, FileName, Count);
    Prepared.CachedCode := nil;
    Prepared.UsedCache := Code <> nil;
    if Code <> nil then
      Prepared.CompiledCount := Count;
  end;
  if Code = nil then
  begin
    Prepared.Parse;
    if not Prepared.Parsed then
      Exit(EvaluateCode(Prepared.Utf8Source, FileName, False));
    Prepared.TakeProgram(Program_);
    try
      Code := CompileResolvedProgram(FRealm, Program_, Prepared.Source, FileName);
    except
      on Syntax: EJsSyntaxError do
        { An error only the compiler finds: reported as Evaluate does. }
        Exit(EvaluateCode(Prepared.Utf8Source, FileName, False));
    end;
  end;
  if Prepared.KeepCode then
    Prepared.KeptCode := KeepScriptCode(Code);
  Result := RunCompiled(Code);
end;

function TJsEngine.KeepScriptCode(Code: TJsCode): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FKeptCodes) do
    if FKeptCodes[Index] = nil then
    begin
      FKeptCodes[Index] := Code;
      Exit(Index);
    end;
  SetLength(FKeptCodes, Length(FKeptCodes) + 1);
  Result := High(FKeptCodes);
  FKeptCodes[Result] := Code;
end;

function TJsEngine.SerializeKeptScript(Handle: Integer; out Bytes: TBytes; out CompiledCount: Integer): Boolean;
begin
  Bytes := nil;
  CompiledCount := 0;
  if (Handle < 0) or (Handle > High(FKeptCodes)) or (FKeptCodes[Handle] = nil) then
    Exit(False);
  Result := SerializeScriptCode(FRealm, FKeptCodes[Handle], Bytes, CompiledCount);
end;

procedure TJsEngine.ReleaseKeptScript(Handle: Integer);
begin
  if (Handle >= 0) and (Handle <= High(FKeptCodes)) then
    FKeptCodes[Handle] := nil;
end;

{ Compiles a script; a syntax error raises EJsError naming where. }
function TJsEngine.CompileReporting(const Source: UnicodeString; const FileName: string;
  SharedText: Boolean): TJsCode;
var
  Error: EJsError;
begin
  try
    Result := CompileScript(FRealm, Source, FileName, False, SharedText);
  except
    on Syntax: EJsSyntaxError do
    begin
      Error := EJsError.Create('SyntaxError: ' + Syntax.Message + ' (' + FileName + ':' + IntToStr(Syntax.Line) +
        ':' + IntToStr(Syntax.Column) + ')');
      Error.ErrorName := 'SyntaxError';
      Error.StackText := Error.Message;
      raise Error;
    end;
  end;
end;

function TJsEngine.RunCompiled(Code: TJsCode): TJsValue;
begin
  Result := FRealm.RunScript(Code);
  if Result = JsException then
    RaiseException;
  FinishCall;
end;

function TJsEngine.TryEvaluate(const Source, FileName: string; out Value: TJsValue; out ErrorText: string): Boolean;
begin
  Value := JsUndefined;
  ErrorText := '';
  try
    Value := Evaluate(Source, FileName);
    Result := True;
  except
    on Error: EJsError do
    begin
      ErrorText := Error.Message;
      Result := False;
    end;
  end;
end;

function TJsEngine.Call(F, This: TJsValue; const Args: array of TJsValue): TJsValue;
begin
  if Length(Args) = 0 then
    Result := FRealm.Call(F, This, nil, 0)
  else
    Result := FRealm.Call(F, This, @Args[0], Length(Args));
  if Result = JsException then
    RaiseException;
  FinishCall;
end;

function TJsEngine.Construct(F: TJsValue; const Args: array of TJsValue): TJsValue;
begin
  if Length(Args) = 0 then
    Result := FRealm.Construct(F, nil, 0, F)
  else
    Result := FRealm.Construct(F, @Args[0], Length(Args), F);
  if Result = JsException then
    RaiseException;
  FinishCall;
end;

procedure TJsEngine.RunJobs;
begin
  if not FRealm.RunJobs then
    RaiseException;
  FinishCall;
end;

function TJsEngine.PendingJobs: Integer;
begin
  Result := FRealm.PendingJobCount;
end;

function TJsEngine.TakeUnhandledRejectedPromises(out Promises: TJsValueList): TJsValueList;
begin
  Promises := Copy(FRealm.UnhandledRejections);
  Result := TakeUnhandledRejections;
end;

function TJsEngine.TakeLateHandledRejections: TJsValueList;
begin
  Result := FRealm.LateHandledRejections;
  FRealm.LateHandledRejections := nil;
end;

function TJsEngine.PromiseIsHandled(const Value: TJsValue): Boolean;
var
  Item: TJsObject;
begin
  Result := False;
  if not JsIsObject(Value) then
    Exit;
  Item := JsAsObject(Value);
  Result := (Item is TJsPromise) and TJsPromise(Item).IsHandled;
end;

function TJsEngine.TakeUnhandledRejections: TJsValueList;
var
  Index: Integer;
  Promise: TJsObject;
begin
  Result := nil;
  SetLength(Result, Length(FRealm.UnhandledRejections));
  for Index := 0 to High(FRealm.UnhandledRejections) do
  begin
    Promise := JsAsObject(FRealm.UnhandledRejections[Index]);
    if Promise is TJsPromise then
      Result[Index] := TJsPromise(Promise).Value
    else
      Result[Index] := JsUndefined;
  end;
  FRealm.UnhandledRejections := nil;
end;

function TJsEngine.GlobalObject: TJsObject;
begin
  Result := FRealm.GlobalObject;
end;

function TJsEngine.NewObject: TJsObject;
begin
  Result := FRealm.NewPlainObject;
end;

function TJsEngine.NewArray(const Values: array of TJsValue): TJsValue;
begin
  if Length(Values) = 0 then
    Result := JsObjectValue(FRealm.NewArray(0))
  else
    Result := JsObjectValue(FRealm.NewArrayFrom(@Values[0], Length(Values)));
end;

function TJsEngine.NewString(const Text: string): TJsValue;
begin
  Result := FRealm.NewString(Text);
end;

function TJsEngine.NewNumber(Value: Double): TJsValue;
begin
  Result := JsNumber(Value);
end;

function TJsEngine.GetProperty(Target: TJsValue; const Name: string): TJsValue;
begin
  Result := Js.Operations.GetProperty(FRealm, Target, FRealm.Intern(Name));
  if Result = JsException then
    RaiseException;
end;

procedure TJsEngine.SetProperty(Target: TJsValue; const Name: string; Value: TJsValue);
begin
  if not Js.Operations.SetProperty(FRealm, Target, FRealm.Intern(Name), Value, True) then
    RaiseException;
end;

function TJsEngine.ToText(Value: TJsValue): string;
var
  Text: TJsString;
begin
  Text := ToJsString(FRealm, Value);
  if Text = nil then
    RaiseException;
  Result := StringToUtf8(FRealm.Heap, Text);
end;

function TJsEngine.ToNumber(Value: TJsValue): Double;
begin
  if not ToDouble(FRealm, Value, Result) then
    RaiseException;
end;

function TJsEngine.Inspect(Value: TJsValue): string;
begin
  Result := InspectNested(FRealm, Value);
end;

function TJsEngine.DefineFunction(Target: TJsObject; const Name: string; Callback: TJsNativeCallback;
  Length: Integer; Magic: Integer): TJsNativeFunction;
begin
  Result := NewNativeFunction(FRealm, Name, Callback, Length, Magic);
  Target.DefineData(FRealm, FRealm.Intern(Name), JsObjectValue(Result), PropertyHidden);
end;

function TJsEngine.DefineMethod(Target: TJsObject; const Name: string; Method: TJsNativeMethod;
  Length: Integer): TJsNativeFunction;
begin
  Result := NewNativeFunction(FRealm, Name, nil, Length);
  Result.Method := Method;
  Target.DefineData(FRealm, FRealm.Intern(Name), JsObjectValue(Result), PropertyHidden);
end;

procedure TJsEngine.DefineValue(Target: TJsObject; const Name: string; Value: TJsValue);
begin
  Target.DefineData(FRealm, FRealm.Intern(Name), Value, PropertyHidden);
end;

function TJsEngine.NewArrayBuffer(ByteLength: SizeInt): TJsValue;
var
  Buffer: TJsArrayBuffer;
begin
  Buffer := Js.ArrayBuffers.NewArrayBuffer(FRealm, FRealm.Intrinsics[inArrayBufferPrototype], ByteLength);
  if Buffer = nil then
    RaiseException;
  Result := JsObjectValue(Buffer);
end;

function TJsEngine.NewArrayBufferFrom(Data: Pointer; ByteLength: SizeInt): TJsValue;
var
  Bytes: PByte;
  Count: SizeInt;
begin
  Result := NewArrayBuffer(ByteLength);
  if (ByteLength > 0) and BufferSourceData(Result, Bytes, Count) then
    Move(Data^, Bytes^, ByteLength);
end;

function TJsEngine.NewExternalArrayBuffer(Data: Pointer; ByteLength: SizeInt; FreeProc: TJsBufferFreeProc;
  Context: Pointer): TJsValue;
begin
  Result := JsObjectValue(Js.ArrayBuffers.NewExternalArrayBuffer(FRealm, Data, ByteLength, FreeProc, Context));
end;

function TJsEngine.NewTypedArray(Kind: TJsTypedArrayKind; Buffer: TJsValue; ByteOffset: SizeInt;
  Length: SizeInt): TJsValue;
var
  Arguments: array[0..2] of TJsValue;
  Count: Integer;
begin
  Arguments[0] := Buffer;
  Arguments[1] := JsNumber(ByteOffset);
  Arguments[2] := JsNumber(Length);
  Count := 3;
  if Length < 0 then
    Count := 2;
  Result := Construct(JsObjectValue(FRealm.Intrinsics[TypedArrayConstructors[Kind]]), Arguments[0..Count - 1]);
end;

function TJsEngine.NewUint8Array(Data: Pointer; ByteLength: SizeInt): TJsValue;
var
  Buffer: TJsValue;
  Mark: Integer;
begin
  Buffer := NewArrayBufferFrom(Data, ByteLength);
  Mark := FRuntime.PushRoot(Buffer);
  try
    Result := NewTypedArray(taUint8, Buffer, 0, ByteLength);
  finally
    FRuntime.PopRoots(Mark);
  end;
end;

function TJsEngine.BufferSourceData(Value: TJsValue; out Data: PByte; out ByteLength: SizeInt): Boolean;
begin
  Result := BufferSourceBytes(Value, Data, ByteLength);
end;

function TJsEngine.DetachArrayBuffer(Value: TJsValue; out Data: Pointer; out ByteLength: SizeInt): Boolean;
begin
  Data := nil;
  ByteLength := 0;
  if not IsArrayBuffer(Value) or TJsArrayBuffer(JsAsObject(Value)).Shared then
    Exit(False);
  Result := TakeArrayBufferData(FRealm, TJsArrayBuffer(JsAsObject(Value)), Data, ByteLength);
end;

function TJsEngine.IsArrayBuffer(Value: TJsValue): Boolean;
begin
  Result := JsIsObject(Value) and (JsAsObject(Value) is TJsArrayBuffer);
end;

function TJsEngine.IsTypedArray(Value: TJsValue): Boolean;
begin
  Result := JsIsObject(Value) and (JsAsObject(Value) is TJsTypedArray);
end;

function TJsEngine.GetModuleResolver: TJsModuleResolver;
begin
  Result := ModuleLoaderOf(FRealm).Resolver;
end;

procedure TJsEngine.SetModuleResolver(Value: TJsModuleResolver);
begin
  ModuleLoaderOf(FRealm).Resolver := Value;
end;

function TJsEngine.GetModuleFetcher: TJsModuleFetcher;
begin
  Result := ModuleLoaderOf(FRealm).Fetcher;
end;

procedure TJsEngine.SetModuleFetcher(Value: TJsModuleFetcher);
begin
  ModuleLoaderOf(FRealm).Fetcher := Value;
end;

function TJsEngine.GetModuleMetaHook: TJsModuleMetaHook;
begin
  Result := ModuleLoaderOf(FRealm).MetaHook;
end;

procedure TJsEngine.SetModuleMetaHook(Value: TJsModuleMetaHook);
begin
  ModuleLoaderOf(FRealm).MetaHook := Value;
end;

function TJsEngine.EvaluateModule(const Source, Key: string): TJsValue;
var
  Handle: Integer;
  Promise: TJsPromise;
begin
  CheckEnterable;
  Result := ModuleLoaderOf(FRealm).EvaluateSource(Source, Key);
  if Result = JsException then
    RaiseException;
  Handle := Protect(Result);
  try
    RunJobs;
    Promise := TJsPromise(JsAsObject(Result));
    if Promise.State = psRejected then
    begin
      { Reported here, not as an unhandled rejection. }
      Promise.IsHandled := True;
      if Assigned(JsRejectionTracker) then
        JsRejectionTracker(FRealm, Promise, True);
      FRuntime.Exception := Promise.Value;
      FRuntime.HasException := True;
      RaiseException;
    end;
  finally
    Unprotect(Handle);
  end;
end;

function TJsEngine.StartModule(const Source, Key: string): TJsValue;
var
  Started: TJsValue;
begin
  Result := StartModule(Source, Key, Started);
end;

function TJsEngine.StartModule(const Source, Key: string; out Started: TJsValue): TJsValue;
var
  Handle, StartedHandle: Integer;
  Promise: TJsPromise;
  Error: TJsValue;
begin
  CheckEnterable;
  Result := ModuleLoaderOf(FRealm).EvaluateSource(Source, Key, Started);
  if Result = JsException then
  begin
    Error := FRuntime.TakeException;
    Promise := NewPromise(FRealm);
    RejectPromise(FRealm, Promise, Error);
    Result := JsObjectValue(Promise);
    Promise := NewPromise(FRealm);
    RejectPromise(FRealm, Promise, Error);
    Started := JsObjectValue(Promise);
  end;
  Handle := Protect(Result);
  StartedHandle := Protect(Started);
  try
    RunJobs;
  finally
    Unprotect(StartedHandle);
    Unprotect(Handle);
  end;
end;

function TJsEngine.ImportModule(const Specifier: string; const ReferrerKey: string): TJsValue;
begin
  CheckEnterable;
  Result := ModuleLoaderOf(FRealm).Import(Specifier, ReferrerKey, False);
end;

function TJsEngine.ModuleNamespace(const Key: string): TJsValue;
var
  Module: TJsModule;
begin
  Module := ModuleLoaderOf(FRealm).ModuleFor(Key);
  if (Module = nil) or (Module.Status in [msNew, msUnlinked, msLinking]) then
    Exit(JsUndefined);
  Result := JsObjectValue(GetModuleNamespace(FRealm, Module));
end;

function HostConstructorRefused(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := R.ThrowTypeError('Illegal constructor');
end;

function TJsEngine.DefineClass(const Name: string; Callback: TJsNativeCallback; Length: Integer;
  Parent: TJsHostClass): TJsHostClass;
var
  ParentPrototype: TJsObject;
begin
  Result := TJsHostClass.Create;
  Result.Name := Name;
  if Parent <> nil then
    ParentPrototype := Parent.Prototype
  else
    ParentPrototype := FRealm.Intrinsics[inObjectPrototype];
  { Its members may be made on first use (Js.LazyMembers). }
  Result.Prototype := NewLazyMembersObject(FRealm, ParentPrototype);
  FRealm.NoteIsPrototype(Result.Prototype);
  if not Assigned(Callback) then
    Callback := @HostConstructorRefused;
  Result.Constructor_ := DefineConstructor(FRealm, FRealm.GlobalObject, Name, Callback, Length, Result.Prototype);
  Result.Constructor_.HostData := Result;
  if Parent <> nil then
    Result.Constructor_.Proto := Parent.Constructor_;
  Result.Prototype.DefineData(FRealm, FRealm.Runtime.SymbolValue(wsToStringTag), FRealm.NewString(Name),
    PropertyConfigurable);
  SetLength(FHostClasses, System.Length(FHostClasses) + 1);
  FHostClasses[High(FHostClasses)] := Result;
end;

function TJsEngine.Protect(Value: TJsValue): Integer;
begin
  if System.Length(FFreeRoots) > 0 then
  begin
    Result := FFreeRoots[High(FFreeRoots)];
    SetLength(FFreeRoots, High(FFreeRoots));
  end
  else
  begin
    Result := System.Length(FRoots);
    SetLength(FRoots, Result + 1);
  end;
  FRoots[Result] := Value;
end;

procedure TJsEngine.Unprotect(Handle: Integer);
begin
  if (Handle < 0) or (Handle >= System.Length(FRoots)) then
    Exit;
  FRoots[Handle] := JsUndefined;
  SetLength(FFreeRoots, System.Length(FFreeRoots) + 1);
  FFreeRoots[High(FFreeRoots)] := Handle;
end;

function TJsEngine.Protected(Handle: Integer): TJsValue;
begin
  Result := FRoots[Handle];
end;

procedure TJsEngine.Interrupt;
begin
  FRuntime.InterruptRequested := True;
end;

procedure TJsEngine.CollectGarbage;
begin
  FRuntime.Heap.Collect;
end;

function TJsEngine.HeapBytes: Int64;
begin
  Result := FRuntime.Heap.BytesAllocated;
end;

function TJsEngine.CollectorStatistics: TJsCollectorStatistics;
begin
  Result.Collections := FRuntime.Heap.Collections;
  Result.LongestPause := FRuntime.Heap.LongestPause;
  Result.TotalPause := FRuntime.Heap.TotalPause;
  Result.MarkTime := FRuntime.Heap.MarkTime;
  Result.SweepTime := FRuntime.Heap.SweepTime;
end;

function TJsEngine.PeakHeapBytes: Int64;
begin
  Result := FRuntime.Heap.PeakBytes;
end;

function TJsEngine.GetMemoryLimit: Int64;
begin
  Result := FRuntime.Heap.MemoryLimit;
end;

procedure TJsEngine.SetMemoryLimit(Value: Int64);
begin
  FRuntime.Heap.MemoryLimit := Value;
end;

end.
