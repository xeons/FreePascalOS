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
  The binding context: one JavaScript engine (one realm) and the window
  and document it scripts, the wrappers of native objects, and the
  conversions every implementation routine shares.

  Wrappers
  --------
  A wrapper is a TBindingWrapper (a libjavascript host object) whose
  NativeData is the native object. Its interface is found through its
  host class (TBindingClass, the data of the host class's tracer).
  How the native object lives depends on its kind:

  - Nodes: one wrapper per node, made the first time script sees the
    node and kept in the node's ScriptWrapper slot. The wrapper holds a
    reference to the node (Retain/Release), so the node lives at least as
    long as its wrapper.
  - Events: the same with TEvent's reference count and slot.
  - Objects a node owns (childNodes, children, classList, attributes):
    the wrapper's Owner is the node's wrapper, which keeps the node and
    thereby the object alive; [SameObject] caches keep their identity.
  - Objects of their own (a static NodeList, a URL, a TextDecoder): the
    wrapper owns and frees them.

  Wrapper lifetime and the node tree
  ----------------------------------
  The node's slot does not keep the wrapper alive (the collector cannot
  see it), and nodes keep wrappers alive only through groups: a node's
  group is the root of its tree (the document for a connected node, the
  root of a detached subtree; an Attr belongs to its element's group, a
  template's contents to the template's). While the collector marks, a
  weak processor (MarkLiveGroups) finds the groups that have a marked
  wrapper and marks every other wrapper of those groups, repeating until
  nothing more is marked. The window's document wrapper is a root, so
  every wrapper of a connected node lives, with its expando properties,
  event listeners and handlers, as long as its node stays in the
  document; and script never sees two wrappers for one node. A node with
  pending activity (TNode.BeginPendingActivity: an image loading outside
  the document) is a root too, until the event it waits for has fired.

  Cycles are fine: a detached subtree whose wrappers only refer to each
  other (expandos, listeners closing over nodes) has no marked wrapper
  from outside, so the whole group dies in one collection. The wrappers'
  destructors release their nodes; the DOM's CollectGarbage (between
  tasks) frees the unreferenced detached subtrees. A wrapper that dies
  disables its node's script listeners (nothing can reach them), so the
  DOM never calls a dead JavaScript function.

  The JavaScript side of listeners (TScriptEventListener) and event
  handlers is marked by the wrapper of their target (Trace); the
  window's by the context's root provider.
}
unit Web.Bindings.Context;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  fgl,
  Web.IdMaps,
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Atoms,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Interpreter,
  Js.Engine,
  Web.Script.Watchdog,
  Web.Atoms,
  Web.Namespaces,
  Web.Dom.Events,
  Web.Dom.Exceptions,
  Web.Dom,
  Web.Dom.UiEvents,
  Web.Dom.DataTransfer,
  Web.Dom.SecurityEvents,
  Web.Dom.FormControls,
  Web.Bindings.Types,
  Web.Bindings.Strings,
  Web.Bindings.Listeners,
  Web.UserActivation,
  Web.ScriptEnvironment;

const
  { TBindingWrapper.WrapperFlags }
  WrapperOwnsNative = 1;
  WrapperIsNode = 2;
  WrapperIsEvent = 4;
  WrapperIsRange = 8;
  { The native object is a libcss rule or sheet whose HostData is this
    wrapper (Web.Bindings.StyleSheets). }
  WrapperIsCssObject = 16;

type
  TBindingContext = class;

  { A DOMException's native object. }
  TDomExceptionData = class
  public
    Name: string;
    Message: string;
  end;

  { A native object holding script values: its wrapper keeps them alive
    (the wrapper's class traces them through TraceValues). }
  TBindingTracedObject = class
  public
    procedure TraceValues(Tracer: TJsTracer); virtual; abstract;
  end;

  { One per interface and context: the host class's tracer data. }
  TBindingClass = class
  public
    Context: TBindingContext;
    InterfaceId: Integer;
    HostClass: TJsHostClass;
    Flags: Word;
    CacheSlotCount: Integer;
    procedure TraceNative(HostClass_: TJsHostClass; NativeData: Pointer; Tracer: TJsTracer);
  end;

  TBindingWrapper = class(TJsHostObject)
  public
    RegistryIndex: Integer;
    WrapperFlags: Byte;
    { [SameObject] values and event handlers (slot 0). }
    Cache: TJsValueList;
    { The wrapper whose native object owns this one's. }
    Owner: TJsValue;
    destructor Destroy; override;
    procedure Trace(Tracer: TJsTracer); override;
    function Binding: TBindingClass; inline;
    function CachedValue(Slot: Integer): TJsValue;
    procedure SetCachedValue(Slot: Integer; Value: TJsValue);
  end;

  TBindingWrapperClass = class of TBindingWrapper;
  TBindingWrapperArray = array of TBindingWrapper;

  { Makes an interface's objects (Web.Bindings.Install does it the first
    time an interface is needed). }
  TInterfaceInstaller = procedure(Context: TBindingContext; InterfaceId: Integer);

  TFormControlState = Web.Dom.FormControls.TFormControlState;

  { Objects a window has one of. }
  TWindowSingleton = (SingletonLocation, SingletonNavigator, SingletonHistory, SingletonHistoryState,
    SingletonScrollRestoration, SingletonWindowName, SingletonStructuredClone, SingletonPlatformNatives,
    SingletonPlatformInternal, SingletonSelection);

  { Where console messages go (Level: 'log', 'error'). }
  TConsoleMessageEvent = procedure(const Level, Text: string) of object;


  TBindingContext = class(TBindingListenerOwner)
  private
    FEngine: TJsEngine;
    FDocument: TDocument;
    FWindow: TEventTarget;
    FOwnsWindow: Boolean;
    FEnvironment: TScriptEnvironment;
    FOwnsEnvironment: Boolean;
    FNodeWrappers: TBindingWrapperArray;
    FNodeWrapperCount: Integer;
    FEventWrappers: TBindingWrapperArray;
    FEventWrapperCount: Integer;
    { An isolated world (Web.Script.IsolatedWorlds) keeps its wrappers of
      nodes, events and ranges here, by native object, not in their
      ScriptWrapper slots (which are the page's). }
    FIsolatedWorld: Boolean;
    FIsolatedWrappers: TIdMap;
    FPageWorld: TBindingContext;
    { The page's isolated worlds: freed after its engine (their wrappers
      are cells of its heap), as frames are. }
    FIsolatedWorlds: array of TBindingContext;
    FGroupRoots: array of TNode;
    FGroupRootsValid: Boolean;
    FLiveGroups: array of TNode;
    FLiveGroupCount: Integer;
    FCallDepth: Integer;
    { Entries into script still running, counting the microtask
      checkpoint after the outermost; the slow script watchdog's slot
      while it is above zero. }
    FWatchedDepth: Integer;
    FWatchdogSlot: Integer;
    FOnConsoleMessage: TConsoleMessageEvent;
    { An exception is being reported (its error event is out). }
    FReportingException: Boolean;
    FDestroying: Boolean;
    FWindowHandlers: TJsValue;
    FCheckpointRunning: Boolean;
    FCheckpointCleanup: Boolean;
    FReportedExceptions: Integer;
    FTimeOrigin: QWord;
    FTimeOriginUnix: Double;
    FSingletons: array[TWindowSingleton] of TJsValue;
    FCurrentScript: TElement;
    FParentContext: TBindingContext;
    FFrameElement: TElement;
    FChildFrames: array of TBindingContext;
    { FrameAt's list, the open frames in tree order, kept while the DOM
      and the frames are as they were (scripts walk window.frames, and
      look frames up by name, over and over: sorting each time took
      seconds on pages with hundreds of ad frames). }
    FOrderedFrames: array of TBindingContext;
    FOrderedDomVersion: LongWord;
    FOrderedChildCount: Integer;
    FOrderedOpenCount: Integer;
    FOrderedValid: Boolean;
    FClosed: Boolean;
    { A closed window's realm is kept (marked) in a collection while
      its global or a wrapper of it is reachable; Kept: it was in the
      last one (or none ran since it closed), so its objects still work. }
    FClosedRealmKept: Boolean;
    FClosedRealmMarked: Boolean;
    procedure OrderFrames;
    procedure FreeChildFrames;
    procedure RemoveChildFrame(Child: TBindingContext);
    procedure MarkRoots(Tracer: TJsTracer);
    function ClosedRealmReachable: Boolean;
    function MarkLiveGroups(Tracer: TJsTracer; Phase: Integer): Boolean;
    function GroupIsLive(Root: TNode): Boolean;
    procedure AddLiveGroup(Root: TNode);
    procedure RegisterWrapper(var List: TBindingWrapperArray; var Count: Integer; Wrapper: TBindingWrapper);
    procedure UnregisterWrapper(var List: TBindingWrapperArray; var Count: Integer; Wrapper: TBindingWrapper);
    procedure WriteConsole(const Text: string; IsError: Boolean);
    function CompileStringsAllowed(Realm: TJsRealm; const Source: UnicodeString; Kind: TJsCompileKind;
      Trusted: Boolean): Boolean;
    function CodeForEval(Realm: TJsRealm; Value: TJsValue): TJsValue;
    function PlatformCallback(const Name: string): TJsValue;
    function NewWrapper(WrapperClass: TBindingWrapperClass; Native: TObject; InterfaceId: Integer;
      Owned: Boolean; Prototype: TJsObject): TJsValue;
  protected
    FDocumentObserver: TDocumentObserver;
    { A node wrapper was made (the script context adds its observer). }
    procedure NodeWrapped(Node: TNode); virtual;
    { The wrapper of Node is going: its node keeps no script state. }
    procedure NodeWrapperDying(Node: TNode); virtual;
  public
    { Filled by the installer (Web.Bindings.Install): per interface its
      class and parent, the interface of each HTML element name by atom,
      and the wrapper class of legacy platform objects. }
    InterfaceClasses: array of TBindingClass;
    InterfaceParents: array of SmallInt;
    ElementInterfaces: array of SmallInt;
    IndexedWrapperClass: TBindingWrapperClass;
    InterfaceInstaller: TInterfaceInstaller;
    { The accessor functions of event handler attributes by name, shared
      by the interfaces that have them (the installer's); the prototypes
      keep them alive. }
    EventHandlerAccessors: TStringList;
    { The mutation observers' state (Web.Bindings.MutationObservers),
      freed after the engine. }
    MutationObservers: TObject;
    { The window's timers (Web.Script.Timers), freed after the engine. }
    Timers: TObject;
    { The cross-origin views of other windows made for this window's
      script (Web.Bindings.CrossOrigin), alive while it is open. }
    CrossOriginTargets: array of TBindingContext;
    CrossOriginViews: array of TJsValue;
    { The window's user activation (Web.Script.UserActivation; an
      isolated world's is its page's). }
    UserActivation: TUserActivationState;
    { How many index properties (window[0] ...) the global object has
      for its frames. }
    FrameIndexCount: Integer;
    { The frame names it defined on the global object (window[name]). }
    FrameNameKeys: array of string;
    { The realms of its dedicated workers (Web.Script.NativeWorkers):
      engines sharing its runtime, their jobs run at its microtask
      checkpoints, freed after its engine. }
    WorkerEngines: array of TJsEngine;
    { AWindow: the window event target the loader made (the navigable's
      TWebWindow, whose load event and timers it drives); nil makes one
      of the context's own. }
    constructor Create(ADocument: TDocument; AEnvironment: TScriptEnvironment; AWindow: TEventTarget = nil);
    { The window of a nested navigable (an iframe's): a realm in Parent's
      engine, so objects pass between the two. Parent frees it (after its
      engine). AWindow: the child navigable's window (nil: one of the
      context's own). }
    constructor CreateFrame(ADocument: TDocument; AEnvironment: TScriptEnvironment; Parent: TBindingContext;
      AFrameElement: TElement; AWindow: TEventTarget = nil);
    { An isolated world over Page's document and window: a realm of its
      own in Page's engine (its own globals and built-ins, its own
      wrappers of the same nodes), not one of Page's frames. Page frees
      it, after its engine. }
    constructor CreateIsolatedWorld(Page: TBindingContext);
    destructor Destroy; override;

    { Nested navigables (iframes) }
    { The window of a frame element's content, nil if none (or closed). }
    function FrameOf(Element: TElement): TBindingContext;
    { The live child windows in the order their elements were inserted. }
    function FrameCount: Integer;
    function FrameAt(Index: Integer): TBindingContext;
    { The first open child window whose name (window.name) is Name, nil
      if none (window[name], frames[name]). }
    function FrameNamed(const Name: string): TBindingContext;
    { The frame element went from the document: its window closes (no
      longer reachable as contentWindow; its realm stops being a root),
      and its isolated world with it. }
    procedure Close;
    { The window event target it was given goes before the context (a
      frame's document was left): its listeners (and its isolated
      world's) are dropped and the context gets a target of its own,
      which its isolated world then shares. }
    procedure DetachWindow;
    { The top-level window's context. }
    function TopContext: TBindingContext;
    property ParentContext: TBindingContext read FParentContext;
    property FrameElement: TElement read FFrameElement;
    property Closed: Boolean read FClosed;
    { A closed window whose realm is still whole: its wrappers' members
      may run (Web.Bindings.Dispatch). }
    property ClosedRealmKept: Boolean read FClosedRealmKept;

    { Interfaces }
    function IsInterface(InterfaceId, Ancestor: Integer): Boolean;
    { The interface's class, its objects made if they were not yet. }
    function EnsureInterface(InterfaceId: Integer): TBindingClass;
    function InterfaceForNode(Node: TNode): Integer;
    function HostClassOf(InterfaceId: Integer): TJsHostClass;
    function PrototypeOf(InterfaceId: Integer): TJsObject;

    { Wrappers }
    function WrapNode(Node: TNode): TJsValue;
    { The wrapper this context made of a node, an event or a range (nil
      for none): the object's slot, or an isolated world's own map. }
    function StoredWrapper(Native: TObject): TBindingWrapper;
    procedure StoreWrapper(Native: TObject; Wrapper: TBindingWrapper);
    procedure ForgetWrapper(Native: TObject);
    { Makes this new context an isolated world: a realm of its own over
      the same document and window, whose wrappers are its own. Called
      before it wraps anything. }
    procedure MakeIsolatedWorld;
    property IsolatedWorld: Boolean read FIsolatedWorld;
    { An isolated world's page context (nil for others). }
    property PageWorld: TBindingContext read FPageWorld;
    function WrapEvent(Event: TEvent): TJsValue;
    { A live range's wrapper (one per range, holding a reference to it);
      Prototype nil for the interface's. }
    function WrapRange(Range: TLiveRange; InterfaceId: Integer; Prototype: TJsObject = nil): TJsValue;
    { A wrapper of an object: Owned (freed with the wrapper), or kept
      alive by OwnerWrapper. }
    function WrapObject(Native: TObject; InterfaceId: Integer; Owned: Boolean;
      OwnerWrapper: TJsValue): TJsValue;
    { A wrapper of a class of its own (an exotic object). }
    function WrapObjectAs(WrapperClass: TBindingWrapperClass; Native: TObject; InterfaceId: Integer;
      Owned: Boolean; OwnerWrapper: TJsValue): TJsValue;
    { A wrapper with an explicit prototype (constructors called through
      a subclass). }
    function WrapObjectWithPrototype(Native: TObject; InterfaceId: Integer; Owned: Boolean;
      Prototype: TJsObject): TJsValue;
    { An event target's wrapper: a node's, the window's (the global),
      a standalone target's. }
    function WrapTarget(Target: TEventTarget): TJsValue;
    { Value's native object when it is a wrapper of InterfaceId (or of a
      descendant), else nil. The global object is the window. }
    function Unwrap(Value: TJsValue; InterfaceId: Integer): TObject;
    function WrapperOf(Value: TJsValue): TBindingWrapper;
    function NodeWrapperCount: Integer;
    { The prototype a constructor called with NewTarget gives (a
      subclass's), else the interface's. }
    function PrototypeForConstruct(const Call: TBindingCall): TJsObject;
    { The wrapper a constructor returns for a new native object (owned). }
    function ConstructedObject(const Call: TBindingCall; Native: TObject): TJsValue;
    { The same for a new event: the wrapper takes the creator's reference. }
    function ConstructedEvent(const Call: TBindingCall; Event: TEvent): TJsValue;
    { Gives a node made by a constructor the prototype of a subclass's
      new.target. }
    procedure AdjustConstructedPrototype(Value: TJsValue; const Call: TBindingCall);
    { Milliseconds since the time origin (DOMHighResTimeStamp). }
    function Now: Double;
    { The time origin: GetTickCount64 milliseconds, and milliseconds since
      1970 (performance.timeOrigin). The navigation's start when the
      loader sets it, else when the context was made. }
    procedure SetTimeOrigin(Ticks: QWord);
    property TimeOriginTicks: QWord read FTimeOrigin;
    property TimeOriginUnix: Double read FTimeOriginUnix;
    { Calls natives[Name] of the platform scripts (Web.Script.Natives)
      if one set it; False if not set or it threw (reported). }
    function CallPlatform(const Name: string; const Args: array of TJsValue): Boolean;

    { Results }
    function TextValue(const Text: string): TJsValue; inline;
    function NullableText(const Text: string; IsNull: Boolean): TJsValue;
    function NodeValue(Node: TNode): TJsValue;
    function NewArray(const Values: array of TJsValue): TJsValue;
    function StringArray(const Values: array of string): TJsValue;
    function NodeArray(const Nodes: TNodeArray): TJsValue;

    { Errors: a JavaScript exception from a Pascal one (JsException). }
    function ThrowFromException(Error: Exception): TJsValue;
    function NewDomException(const Name, Message: string): TJsValue;
    function ThrowDomException(const Name, Message: string): TJsValue;
    { Reports an uncaught exception value to the console. }
    { FireErrorEvent false: a worker's exception (console only). }
    procedure ReportException(Value: TJsValue; const Where: string = ''; FireErrorEvent: Boolean = True);
    function ErrorEventCancelled(Value: TJsValue): Boolean;
    function IsWorkerRealmValue(Value: TJsValue): Boolean;
    { Takes the pending exception and reports it. }
    procedure ReportPendingException(const Where: string = '');
    procedure Console(const Level, Text: string);
    procedure ReportUnhandledRejections;
    { The console line of a rejection no unhandledrejection listener
      cancelled. }
    procedure LogUnhandledRejection(Reason: TJsValue);

    { Calling script from native code. }
    procedure EnterScript;
    procedure LeaveScript;
    { Calls F; the exception is reported, False then. }
    function CallFunction(F, This: TJsValue; const Args: array of TJsValue; out Value: TJsValue;
      const Where: string = ''): Boolean;
    { Runs the microtasks (promise jobs, mutation observers). }
    procedure PerformMicrotaskCheckpoint; virtual;
    { The next microtask checkpoint ends with natives.onCheckpointCleanup
      (IndexedDB's "cleanup Indexed Database transactions"). }
    procedure RequestCheckpointCleanup;

    { A form control's state (Web.Dom.FormControls: made on first use,
      kept with the element), or nil if it has none. }
    function FormState(Element: TElement): TFormControlState;
    function FindFormState(Element: TElement): TFormControlState;

    { The window's objects (JsUndefined until set). }
    function Singleton(Kind: TWindowSingleton): TJsValue;
    procedure SetSingleton(Kind: TWindowSingleton; Value: TJsValue);

    { document.open, write and close: the script context's parser host
      does them (Web.Script.Context). }
    procedure DocumentOpen(Target: TDocument); virtual;
    procedure DocumentWrite(Target: TDocument; const Text: string); virtual;
    procedure DocumentClose(Target: TDocument); virtual;
    { document.readyState of a document. }
    function ReadyState(Target: TDocument): string; virtual;

    { Listeners (TBindingListenerOwner). }
    procedure InvokeListener(Callback: TJsValue; Event: TEvent); override;
    procedure InvokeEventHandler(EventType: TAtom; Event: TEvent); override;
    { Event handlers: the value for a target (JsNull if none). }
    function EventHandlerMap(Target: TEventTarget; CreateIfMissing: Boolean): TJsObject;

    property Engine: TJsEngine read FEngine;
    property Document: TDocument read FDocument;
    property Window: TEventTarget read FWindow;
    property Environment: TScriptEnvironment read FEnvironment write FEnvironment;
    { The context frees its environment. }
    property OwnsEnvironment: Boolean read FOwnsEnvironment write FOwnsEnvironment;
    property CallDepth: Integer read FCallDepth;
    { How many uncaught exceptions were reported (a platform script
      learns whether its event's listeners threw). }
    property ReportedExceptions: Integer read FReportedExceptions;
    property OnConsoleMessage: TConsoleMessageEvent read FOnConsoleMessage write FOnConsoleMessage;
    property Destroying: Boolean read FDestroying;
    { The script element whose script runs (document.currentScript). }
    property CurrentScript: TElement read FCurrentScript write FCurrentScript;
  end;

const
  DefaultContextHeapLimit = 1024 * 1024 * 1024;

var
  { The first collection threshold of new contexts' engines in bytes (0:
    libjavascript's default); tests make it small to collect often. }
  ContextHeapThreshold: Int64 = 0;
  { The most a page's script heap (its window, frames and workers: one
    heap) may hold in bytes, 0 for no limit. A script that needs more
    after a collection is stopped with an out of memory error, rather
    than the content process growing until the system runs out (a
    content process sets it from its memory limit). }
  ContextHeapLimit: Int64 = DefaultContextHeapLimit;

type
  TContextGoingHook = procedure(Context: TBindingContext);

{ Hooks called at the start of every context's destruction (units with
  per-context state register one). }
procedure AddContextGoingHook(Hook: TContextGoingHook);
{ Hooks called when a frame's window closes (its realm is detached):
  units holding the realm's objects as roots stop marking them. }
procedure AddContextClosingHook(Hook: TContextGoingHook);

{ The context of a realm (natives get the realm). }
function ContextOfRealm(R: TJsRealm): TBindingContext;
{ The closed frame window whose global object Value is, else nil. }
function ClosedContextOfGlobal(const Value: TJsValue): TBindingContext;
{ The script context of a call. }
function CallContext(const Call: TBindingCall): TBindingContext; inline;
{ The DOM text of a JavaScript string value (WTF-8). }
function ValueToText(R: TJsRealm; Value: TJsValue): string;

implementation

uses
  DateUtils,
  Web.Profiling,
  Web.Fetch.BlobUrls,
  Web.Navigation.Events,
  Js.Inspect,
  Css.Stylesheets,
  Web.Encoding.Utf8,
  Web.Fetch.Requests,
  Web.Fetch.CspChecks,
  Web.Fetch.CspTrustedTypes;

var
  Contexts: array of TBindingContext;
  LastContext: TBindingContext;
  ContextGoingHooks: array of TContextGoingHook;
  ContextClosingHooks: array of TContextGoingHook;

procedure AddContextGoingHook(Hook: TContextGoingHook);
begin
  SetLength(ContextGoingHooks, Length(ContextGoingHooks) + 1);
  ContextGoingHooks[High(ContextGoingHooks)] := Hook;
end;

procedure AddContextClosingHook(Hook: TContextGoingHook);
begin
  SetLength(ContextClosingHooks, Length(ContextClosingHooks) + 1);
  ContextClosingHooks[High(ContextClosingHooks)] := Hook;
end;

function ContextOfRealm(R: TJsRealm): TBindingContext;
var
  Index: Integer;
begin
  if (LastContext <> nil) and (LastContext.FEngine.Realm = R) then
    Exit(LastContext);
  for Index := 0 to High(Contexts) do
    if Contexts[Index].FEngine.Realm = R then
    begin
      LastContext := Contexts[Index];
      Exit(LastContext);
    end;
  Result := nil;
end;

function ClosedContextOfGlobal(const Value: TJsValue): TBindingContext;
var
  Index: Integer;
begin
  Result := nil;
  if not JsIsObject(Value) then
    Exit;
  for Index := 0 to High(Contexts) do
    if Contexts[Index].FClosed and (JsObjectValue(Contexts[Index].FEngine.GlobalObject) = Value) then
      Exit(Contexts[Index]);
end;

function CallContext(const Call: TBindingCall): TBindingContext;
begin
  Result := TBindingContext(Call.Context);
end;

function ValueToText(R: TJsRealm; Value: TJsValue): string;
var
  Text: TJsString;
begin
  Text := ToJsString(R, Value);
  if Text = nil then
    raise EBindingPendingException.Create('');
  Result := JsStringToText(R.Heap, Text);
end;

function EventInterfaceOf(Event: TEvent): Integer;
begin
  if Event is TPointerEvent then
    Result := InterfacePointerEvent
  else if Event is TWheelEvent then
    Result := InterfaceWheelEvent
  else if Event is TClipboardEvent then
    Result := InterfaceClipboardEvent
  else if Event is TDragEvent then
    Result := InterfaceDragEvent
  else if Event is TCompositionEvent then
    Result := InterfaceCompositionEvent
  else if Event is TSecurityPolicyViolationEvent then
    Result := InterfaceSecurityPolicyViolationEvent
  else if Event is TMouseEvent then
    Result := InterfaceMouseEvent
  else if Event is TKeyboardEvent then
    Result := InterfaceKeyboardEvent
  else if Event is TFocusEvent then
    Result := InterfaceFocusEvent
  else if Event is TInputEvent then
    Result := InterfaceInputEvent
  else if Event is TUiEvent then
    Result := InterfaceUIEvent
  else if Event is TCustomEvent then
    Result := InterfaceCustomEvent
  else if Event is TAnimationEvent then
    Result := InterfaceAnimationEvent
  else if Event is TTransitionEvent then
    Result := InterfaceTransitionEvent
  else
  if Event is THashChangeEvent then
    Result := InterfaceHashChangeEvent
  else if Event is TPageTransitionEvent then
    Result := InterfacePageTransitionEvent
  else if Event is TPopStateEvent then
    Result := InterfacePopStateEvent
  else if Event is TBeforeUnloadEvent then
    Result := InterfaceBeforeUnloadEvent
  else
    Result := InterfaceEvent;
end;

procedure EventGoing(Event: TEvent);
var
  Wrapper: TBindingWrapper;
  Index: Integer;
begin
  { An isolated world's wrapper of the event (it is in no slot). }
  for Index := 0 to High(Contexts) do
    if Contexts[Index].FIsolatedWorld then
    begin
      Wrapper := Contexts[Index].StoredWrapper(Event);
      if Wrapper <> nil then
      begin
        Wrapper.NativeData := nil;
        Contexts[Index].ForgetWrapper(Event);
      end;
    end;
  Wrapper := TBindingWrapper(Event.ScriptWrapper);
  if Wrapper = nil then
    Exit;
  { The event is freed while its wrapper lives (a Free instead of a
    Release): the wrapper is left without a native object. }
  Wrapper.NativeData := nil;
  Event.ScriptWrapper := nil;
end;

{ TBindingClass }

procedure TBindingClass.TraceNative(HostClass_: TJsHostClass; NativeData: Pointer; Tracer: TJsTracer);
begin
  if (NativeData <> nil) and (TObject(NativeData) is TBindingTracedObject) then
    TBindingTracedObject(NativeData).TraceValues(Tracer);
end;

{ TBindingWrapper }

function TBindingWrapper.Binding: TBindingClass;
begin
  Result := TBindingClass(TMethod(HostClass.Tracer).Data);
end;

function TBindingWrapper.CachedValue(Slot: Integer): TJsValue;
begin
  if Slot < Length(Cache) then
    Result := Cache[Slot]
  else
    Result := JsUndefined;
end;

procedure TBindingWrapper.SetCachedValue(Slot: Integer; Value: TJsValue);
var
  Index, OldLength: Integer;
begin
  if Slot >= Length(Cache) then
  begin
    OldLength := Length(Cache);
    SetLength(Cache, Slot + 1);
    for Index := OldLength to Slot do
      Cache[Index] := JsUndefined;
  end;
  Cache[Slot] := Value;
end;

{ An event keeps the wrapper of a target that is not a node (an
  XMLHttpRequest, an AbortSignal ...): the event does not hold it, and
  script may still ask for event.target. }
procedure TraceEventTarget(Target: TEventTarget; Tracer: TJsTracer);
begin
  if (Target <> nil) and not Target.HeldByEvents and (Target is TStandaloneEventTarget) and
    (TStandaloneEventTarget(Target).ScriptWrapper <> nil) then
    Tracer.MarkCell(TBindingWrapper(TStandaloneEventTarget(Target).ScriptWrapper));
end;

procedure TBindingWrapper.Trace(Tracer: TJsTracer);
var
  Index: Integer;
begin
  inherited Trace(Tracer);
  for Index := 0 to High(Cache) do
    Tracer.MarkValue(Cache[Index]);
  Tracer.MarkValue(Owner);
  if NativeData = nil then
    Exit;
  if (WrapperFlags and WrapperIsEvent) <> 0 then
  begin
    TraceEventTarget(TEvent(NativeData).Target, Tracer);
    TraceEventTarget(TEvent(NativeData).RelatedTarget, Tracer);
  end
  else if TObject(NativeData) is TEventTarget then
    TraceListeners(TEventTarget(NativeData).ListenerList(False), Tracer);
end;

destructor TBindingWrapper.Destroy;
var
  Context: TBindingContext;
  Native: TObject;
begin
  Native := TObject(NativeData);
  Context := Binding.Context;
  if Native <> nil then
  begin
    if (WrapperFlags and WrapperIsNode) <> 0 then
    begin
      Context.UnregisterWrapper(Context.FNodeWrappers, Context.FNodeWrapperCount, Self);
      Context.ForgetWrapper(Native);
      Context.NodeWrapperDying(TNode(Native));
      DisableListeners(TNode(Native).ListenerList(False), Context);
      TNode(Native).Release;
    end
    else if (WrapperFlags and WrapperIsCssObject) <> 0 then
    begin
      if Native is TCssRule then
        TCssRule(Native).HostData := nil
      else if Native is TCssStyleSheet then
        TCssStyleSheet(Native).HostData := nil;
    end
    else if (WrapperFlags and WrapperIsRange) <> 0 then
    begin
      Context.ForgetWrapper(Native);
      TLiveRange(Native).Release;
    end
    else if (WrapperFlags and WrapperIsEvent) <> 0 then
    begin
      Context.UnregisterWrapper(Context.FEventWrappers, Context.FEventWrapperCount, Self);
      Context.ForgetWrapper(Native);
      TEvent(Native).Release;
    end
    else if (WrapperFlags and WrapperOwnsNative) <> 0 then
    begin
      { Only owned natives are looked at: one a node owns may be gone
        already when the heap is freed whole (its node's wrapper went
        first). Standalone event targets are owned by their wrappers. }
      if Native is TStandaloneEventTarget then
      begin
        TStandaloneEventTarget(Native).ScriptWrapper := nil;
        DisableListeners(TStandaloneEventTarget(Native).Listeners, Context);
      end;
      Native.Free;
    end;
    NativeData := nil;
  end;
  inherited Destroy;
end;

{ TBindingContext }

{ CSP's 'unsafe-eval' for eval() and Function() in this window. }
function TBindingContext.PlatformCallback(const Name: string): TJsValue;
var
  Natives: TJsValue;
begin
  Result := JsUndefined;
  Natives := FSingletons[SingletonPlatformNatives];
  if JsIsObject(Natives) then
    Result := FEngine.GetProperty(Natives, Name);
  if not JsIsCallable(Result) then
    Result := JsUndefined;
end;

{ HostEnsureCanCompileStrings: Trusted Types first (code not from a
  TrustedScript goes through the default policy, which must give the
  code back unchanged), then CSP's 'unsafe-eval'. }
function TBindingContext.CompileStringsAllowed(Realm: TJsRealm; const Source: UnicodeString; Kind: TJsCompileKind;
  Trusted: Boolean): Boolean;
var
  Client: TFetchClient;
  Callback, Outcome: TJsValue;
  Args: array[0..1] of TJsValue;
  Mark: Integer;
begin
  Client := TFetchClient(FDocument.SecurityPolicy);
  if not Trusted and CspRequiresTrustedTypes(Client) then
  begin
    Callback := PlatformCallback('onCompileStrings');
    if Callback <> JsUndefined then
    begin
      Args[0] := JsStringValue(NewUtf16String(Realm.Heap, PWord(PUnicodeChar(Source)), Length(Source)));
      Args[1] := JsInteger(Ord(Kind));
      Mark := Realm.Runtime.PushRoot(Args[0]);
      try
        Outcome := Realm.Call(Callback, JsUndefined, @Args[0], 2);
      finally
        Realm.Runtime.PopRoots(Mark);
      end;
      if Outcome = JsException then
      begin
        Realm.Runtime.TakeException;
        Realm.CompileRefusal := 'This document requires ''TrustedScript'' assignment.';
        Exit(False);
      end;
      if not JsIsString(Outcome) or (StringToUnicode(Realm.Heap, JsAsString(Outcome)) <> Source) then
      begin
        Realm.CompileRefusal := 'The default policy changed the code given to ' +
          BoolToStr(Kind = ckFunction, 'Function', 'eval') + '.';
        Exit(False);
      end;
    end;
  end;
  Result := not CspBlocksEval(Client, Utf16ToUtf8(Source));
end;

{ HostGetCodeForEval: a TrustedScript's code (natives.onCodeForEval). }
function TBindingContext.CodeForEval(Realm: TJsRealm; Value: TJsValue): TJsValue;
var
  Callback: TJsValue;
begin
  Callback := PlatformCallback('onCodeForEval');
  if Callback = JsUndefined then
    Exit(JsUndefined);
  Result := Realm.Call(Callback, JsUndefined, @Value, 1);
  if Result = JsException then
  begin
    Realm.Runtime.TakeException;
    Result := JsUndefined;
  end;
end;

constructor TBindingContext.Create(ADocument: TDocument; AEnvironment: TScriptEnvironment; AWindow: TEventTarget);
begin
  CreateFrame(ADocument, AEnvironment, nil, nil);
  if AWindow <> nil then
  begin
    { The loader's window replaces the context's own. }
    FDocument.DefaultView := nil;
    FWindow.Free;
    FWindow := AWindow;
    FOwnsWindow := False;
    FDocument.DefaultView := FWindow;
  end;
end;

constructor TBindingContext.CreateIsolatedWorld(Page: TBindingContext);
begin
  CreateFrame(Page.FDocument, Page.FEnvironment, Page, nil, Page.FWindow);
  FPageWorld := Page;
  SetLength(Page.FIsolatedWorlds, Length(Page.FIsolatedWorlds) + 1);
  Page.FIsolatedWorlds[High(Page.FIsolatedWorlds)] := Self;
  MakeIsolatedWorld;
end;

constructor TBindingContext.CreateFrame(ADocument: TDocument; AEnvironment: TScriptEnvironment;
  Parent: TBindingContext; AFrameElement: TElement; AWindow: TEventTarget);
const
  FrameStackCapacity = 64 * 1024;
  FrameMaximumFrames = 2000;
var
  Singleton_: TWindowSingleton;
  Options: TJsEngineOptions;
begin
  inherited Create;
  Options := TJsEngine.DefaultOptions;
  if ContextHeapThreshold > 0 then
    Options.InitialHeapThreshold := ContextHeapThreshold;
  Options.MemoryLimit := ContextHeapLimit;
  if Parent = nil then
    FEngine := TJsEngine.Create(Options)
  else
  begin
    Options.StackCapacity := FrameStackCapacity;
    Options.MaximumFrames := FrameMaximumFrames;
    FEngine := TJsEngine.CreateSharing(Parent.FEngine, Options);
    { No frame element: an isolated world, not a frame. }
    if AFrameElement <> nil then
    begin
      FParentContext := Parent;
      FFrameElement := AFrameElement;
      FFrameElement.Retain;
      SetLength(Parent.FChildFrames, Length(Parent.FChildFrames) + 1);
      Parent.FChildFrames[High(Parent.FChildFrames)] := Self;
      Parent.FOrderedValid := False;
    end;
  end;
  FDocument := ADocument;
  FDocument.Retain;
  FEnvironment := AEnvironment;
  if FEnvironment = nil then
  begin
    FEnvironment := TScriptEnvironment.Create;
    FOwnsEnvironment := True;
  end;
  FWindow := AWindow;
  FOwnsWindow := AWindow = nil;
  if FOwnsWindow then
    FWindow := TWindowTarget.Create;
  FDocument.DefaultView := FWindow;
  FWindowHandlers := JsUndefined;
  ResetUserActivation(UserActivation);
  SetTimeOrigin(GetTickCount64);
  for Singleton_ := Low(TWindowSingleton) to High(TWindowSingleton) do
    FSingletons[Singleton_] := JsUndefined;
  FEngine.Runtime.Heap.AddRootProvider(@MarkRoots);
  FEngine.Runtime.Heap.AddWeakProcessor(@MarkLiveGroups);
  FEngine.Realm.ConsoleWriter := @WriteConsole;
  FEngine.Realm.CompileStringsCheck := @CompileStringsAllowed;
  FEngine.Realm.CodeForEval := @CodeForEval;
  IndexedWrapperClass := TBindingWrapper;
  SetLength(Contexts, Length(Contexts) + 1);
  Contexts[High(Contexts)] := Self;
  RegisterListenerOwner(Self);
  EventDestroyedHook := @EventGoing;
end;

destructor TBindingContext.Destroy;
var
  Index: Integer;
begin
  FDestroying := True;
  { A frame freed before its parent (its constructor failed, out of
    memory): the parent no longer lists it. }
  if (FParentContext <> nil) and not FParentContext.FDestroying then
    FParentContext.RemoveChildFrame(Self);
  for Index := 0 to High(ContextGoingHooks) do
    ContextGoingHooks[Index](Self);
  RevokeBlobUrlsOf(Self);
  UnregisterListenerOwner(Self);
  if (FWindow <> nil) and (FWindow.ListenerList(False) <> nil) then
    DisableListeners(FWindow.ListenerList(False), Self);
  { The engine's cells go first: the wrappers release their nodes (a
    frame's cells go with the top-level engine, before the frames). }
  FreeAndNil(FEngine);
  FreeAndNil(FIsolatedWrappers);
  for Index := 0 to High(WorkerEngines) do
    WorkerEngines[Index].Free;
  WorkerEngines := nil;
  FreeChildFrames;
  for Index := 0 to High(FIsolatedWorlds) do
    FIsolatedWorlds[Index].Free;
  FIsolatedWorlds := nil;
  if FFrameElement <> nil then
    FFrameElement.Release;
  FreeAndNil(MutationObservers);
  FreeAndNil(Timers);
  for Index := 0 to High(Contexts) do
    if Contexts[Index] = Self then
    begin
      Contexts[Index] := Contexts[High(Contexts)];
      SetLength(Contexts, High(Contexts));
      Break;
    end;
  if LastContext = Self then
    LastContext := nil;
  for Index := 0 to High(InterfaceClasses) do
    InterfaceClasses[Index].Free;
  EventHandlerAccessors.Free;
  if FOwnsWindow and (FDocument <> nil) and (FDocument.DefaultView = FWindow) then
    FDocument.DefaultView := nil;
  if FDocumentObserver <> nil then
    FDocument.RemoveObserver(FDocumentObserver);
  FreeAndNil(FDocumentObserver);
  if FOwnsWindow then
    FWindow.Free;
  if FDocument <> nil then
    FDocument.Release;
  if FOwnsEnvironment then
    FEnvironment.Free;
  inherited Destroy;
end;

procedure TBindingContext.RemoveChildFrame(Child: TBindingContext);
var
  Index: Integer;
begin
  for Index := 0 to High(FChildFrames) do
    if FChildFrames[Index] = Child then
    begin
      Delete(FChildFrames, Index, 1);
      FOrderedValid := False;
      Exit;
    end;
end;

procedure TBindingContext.FreeChildFrames;
var
  Index: Integer;
begin
  for Index := 0 to High(FChildFrames) do
    FChildFrames[Index].Free;
  FChildFrames := nil;
  FOrderedFrames := nil;
  FOrderedValid := False;
end;

function TBindingContext.FrameOf(Element: TElement): TBindingContext;
var
  Index: Integer;
begin
  for Index := 0 to High(FChildFrames) do
    if (FChildFrames[Index].FFrameElement = Element) and not FChildFrames[Index].FClosed then
      Exit(FChildFrames[Index]);
  Result := nil;
end;

function TBindingContext.FrameCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(FChildFrames) do
    if not FChildFrames[Index].FClosed then
      Inc(Result);
end;

function TBindingContext.FrameNamed(const Name: string): TBindingContext;
var
  Index, Matches: Integer;
  Candidate: TBindingContext;
begin
  Result := nil;
  if Name = '' then
    Exit;
  { Mostly a miss, or one frame: tree order only matters among several. }
  Matches := 0;
  for Index := 0 to High(FChildFrames) do
  begin
    Candidate := FChildFrames[Index];
    if (not Candidate.FClosed) and
      (ValueToText(Candidate.Engine.Realm, Candidate.Singleton(SingletonWindowName)) = Name) then
    begin
      Result := Candidate;
      Inc(Matches);
    end;
  end;
  if Matches < 2 then
    Exit;
  OrderFrames;
  for Index := 0 to High(FOrderedFrames) do
  begin
    Candidate := FOrderedFrames[Index];
    if ValueToText(Candidate.Engine.Realm, Candidate.Singleton(SingletonWindowName)) = Name then
      Exit(Candidate);
  end;
end;

{ The open frames in the tree order of their elements, made again when
  the DOM or the frames changed. }
procedure TBindingContext.OrderFrames;
var
  Walk, Position, OpenCount: Integer;
  Candidate: TBindingContext;
begin
  OpenCount := FrameCount;
  if FOrderedValid and (FOrderedDomVersion = DomVersion) and (FOrderedChildCount = Length(FChildFrames)) and
    (FOrderedOpenCount = OpenCount) then
    Exit;
  FOrderedFrames := nil;
  SetLength(FOrderedFrames, OpenCount);
  OpenCount := 0;
  for Walk := 0 to High(FChildFrames) do
  begin
    Candidate := FChildFrames[Walk];
    if Candidate.FClosed then
      Continue;
    { Insertion sort by the elements' places in the document. }
    Position := OpenCount;
    while (Position > 0) and ((Candidate.FFrameElement.CompareDocumentPosition(
      FOrderedFrames[Position - 1].FFrameElement) and DocumentPositionFollowing) <> 0) do
    begin
      FOrderedFrames[Position] := FOrderedFrames[Position - 1];
      Dec(Position);
    end;
    FOrderedFrames[Position] := Candidate;
    Inc(OpenCount);
  end;
  FOrderedDomVersion := DomVersion;
  FOrderedChildCount := Length(FChildFrames);
  FOrderedOpenCount := OpenCount;
  FOrderedValid := True;
end;

{ The open frames in the tree order of their elements (window.frames). }
function TBindingContext.FrameAt(Index: Integer): TBindingContext;
begin
  OrderFrames;
  if (Index >= 0) and (Index <= High(FOrderedFrames)) then
    Result := FOrderedFrames[Index]
  else
    Result := nil;
end;

procedure TBindingContext.Close;
var
  Index: Integer;
begin
  { A frame's window, or the isolated world of one. }
  if FClosed or ((FParentContext = nil) and not FIsolatedWorld) then
    Exit;
  FClosed := True;
  FClosedRealmKept := True;
  CrossOriginTargets := nil;
  CrossOriginViews := nil;
  for Index := 0 to High(FChildFrames) do
    FChildFrames[Index].Close;
  { The frame's isolated world shares its window: it stops with it. }
  for Index := 0 to High(FIsolatedWorlds) do
    FIsolatedWorlds[Index].Close;
  { Nothing calls into the closed window again: its listeners (on any
    target) do nothing, the window's lose their callbacks (no longer
    marked), its timers stop. }
  UnregisterListenerOwner(Self);
  if FWindow.ListenerList(False) <> nil then
    DisableListeners(FWindow.ListenerList(False), Self);
  FreeAndNil(Timers);
  FEngine.Runtime.Heap.RemoveRootProvider(@MarkRoots);
  FEngine.Detach;
  for Index := 0 to High(ContextClosingHooks) do
    ContextClosingHooks[Index](Self);
end;

procedure TBindingContext.DetachWindow;
var
  Index: Integer;
begin
  if FOwnsWindow then
    Exit;
  if FWindow.ListenerList(False) <> nil then
    DisableListeners(FWindow.ListenerList(False), Self);
  { The isolated world shares the window that goes: it shares the new
    one (the page's, which frees it), not a freed target. }
  for Index := 0 to High(FIsolatedWorlds) do
    if FWindow.ListenerList(False) <> nil then
      DisableListeners(FWindow.ListenerList(False), FIsolatedWorlds[Index]);
  FWindow := TWindowTarget.Create;
  FOwnsWindow := True;
  for Index := 0 to High(FIsolatedWorlds) do
    FIsolatedWorlds[Index].FWindow := FWindow;
end;

function TBindingContext.TopContext: TBindingContext;
begin
  Result := Self;
  while Result.FParentContext <> nil do
    Result := Result.FParentContext;
end;

procedure TBindingContext.NodeWrapped(Node: TNode);
begin
end;

procedure TBindingContext.NodeWrapperDying(Node: TNode);
begin
end;

function TBindingContext.FindFormState(Element: TElement): TFormControlState;
begin
  Result := FindFormControlState(Element);
end;

function TBindingContext.FormState(Element: TElement): TFormControlState;
begin
  Result := FormControlState(Element);
end;

procedure TBindingContext.WriteConsole(const Text: string; IsError: Boolean);
begin
  if IsError then
    Console('error', Text)
  else
    Console('log', Text);
end;

procedure TBindingContext.Console(const Level, Text: string);
begin
  if Assigned(FOnConsoleMessage) then
    FOnConsoleMessage(Level, Text)
  else if (Level = 'error') or (Level = 'warn') then
    WriteLn(StdErr, Text)
  else
    WriteLn(Text);
end;

procedure TBindingContext.MarkRoots(Tracer: TJsTracer);
var
  Index: Integer;
  Wrapper: TBindingWrapper;
  Kind: TWindowSingleton;
begin
  FGroupRootsValid := False;
  for Kind := Low(TWindowSingleton) to High(TWindowSingleton) do
    Tracer.MarkValue(FSingletons[Kind]);
  Tracer.MarkValue(FWindowHandlers);
  TraceListeners(FWindow.ListenerList(False), Tracer);
  for Index := 0 to High(CrossOriginViews) do
    Tracer.MarkValue(CrossOriginViews[Index]);
  { The window's document: every wrapper of a connected node lives. }
  if StoredWrapper(FDocument) <> nil then
    Tracer.MarkCell(StoredWrapper(FDocument));
  { Nodes with pending activity (an image whose load event is still to
    come) keep their wrappers, and with them their groups. }
  for Index := 0 to FNodeWrapperCount - 1 do
  begin
    Wrapper := FNodeWrappers[Index];
    if (Wrapper.NativeData <> nil) and TNode(Wrapper.NativeData).HasPendingActivity then
      Tracer.MarkCell(Wrapper);
  end;
  { Events being dispatched keep their wrappers (and expandos). }
  for Index := 0 to FEventWrapperCount - 1 do
  begin
    Wrapper := FEventWrappers[Index];
    if (Wrapper.NativeData <> nil) and TEvent(Wrapper.NativeData).IsDispatching then
      Tracer.MarkCell(Wrapper);
  end;
end;

function GroupRootOf(Node: TNode): TNode;
var
  Next: TNode;
begin
  Result := Node;
  while True do
  begin
    if Result.NodeType = NodeTypeAttribute then
      Next := TAttr(Result).OwnerElement
    else if (Result.NodeType = NodeTypeDocumentFragment) and (TDocumentFragment(Result).Host <> nil) then
      Next := TDocumentFragment(Result).Host
    else
      Next := Result.ParentNode;
    if Next = nil then
      Exit;
    Result := Next;
  end;
end;

{ The live groups are an open addressing set of tree roots, its
  capacity a power of two at least twice the wrapper count. }
{$push}{$Q-}{$R-} { the hash multiplies modulo 2^64 }
function GroupSlot(Root: TNode; Mask: PtrUInt): PtrUInt; inline;
begin
  Result := ((PtrUInt(Root) shr 4) * PtrUInt(2654435761)) and Mask;
end;
{$pop}

function TBindingContext.GroupIsLive(Root: TNode): Boolean;
var
  Mask, Slot: PtrUInt;
begin
  Mask := PtrUInt(Length(FLiveGroups) - 1);
  Slot := GroupSlot(Root, Mask);
  while FLiveGroups[Slot] <> nil do
  begin
    if FLiveGroups[Slot] = Root then
      Exit(True);
    Slot := (Slot + 1) and Mask;
  end;
  Result := False;
end;

procedure TBindingContext.AddLiveGroup(Root: TNode);
var
  Mask, Slot: PtrUInt;
begin
  Mask := PtrUInt(Length(FLiveGroups) - 1);
  Slot := GroupSlot(Root, Mask);
  while FLiveGroups[Slot] <> nil do
  begin
    if FLiveGroups[Slot] = Root then
      Exit;
    Slot := (Slot + 1) and Mask;
  end;
  FLiveGroups[Slot] := Root;
  Inc(FLiveGroupCount);
end;

function TBindingContext.ClosedRealmReachable: Boolean;
var
  Index: Integer;
begin
  if (FEngine.GlobalObject <> nil) and FEngine.GlobalObject.Marked then
    Exit(True);
  for Index := 0 to FNodeWrapperCount - 1 do
    if FNodeWrappers[Index].Marked then
      Exit(True);
  for Index := 0 to FEventWrapperCount - 1 do
    if FEventWrappers[Index].Marked then
      Exit(True);
  Result := False;
end;

function TBindingContext.MarkLiveGroups(Tracer: TJsTracer; Phase: Integer): Boolean;
var
  Index, Capacity: Integer;
  Wrapper: TBindingWrapper;
begin
  Result := False;
  if Phase <> 0 then
  begin
    FGroupRootsValid := False;
    if FClosed then
    begin
      FClosedRealmKept := FClosedRealmMarked;
      FClosedRealmMarked := False;
    end;
    Exit;
  end;
  { Once a collection did not keep it, parts of the realm are freed: it
    is never marked whole again. }
  if FClosed and FClosedRealmKept and not FClosedRealmMarked and ClosedRealmReachable then
  begin
    FEngine.MarkDetached(Tracer);
    FClosedRealmMarked := True;
    Result := True;
  end;
  if not FGroupRootsValid then
  begin
    SetLength(FGroupRoots, FNodeWrapperCount);
    for Index := 0 to FNodeWrapperCount - 1 do
      FGroupRoots[Index] := GroupRootOf(TNode(FNodeWrappers[Index].NativeData));
    FGroupRootsValid := True;
  end;
  Capacity := 16;
  while Capacity < FNodeWrapperCount * 2 do
    Capacity := Capacity * 2;
  if Length(FLiveGroups) <> Capacity then
    SetLength(FLiveGroups, Capacity);
  FillChar(FLiveGroups[0], Capacity * SizeOf(TNode), 0);
  FLiveGroupCount := 0;
  for Index := 0 to FNodeWrapperCount - 1 do
    if FNodeWrappers[Index].Marked then
      AddLiveGroup(FGroupRoots[Index]);
  for Index := 0 to FNodeWrapperCount - 1 do
  begin
    Wrapper := FNodeWrappers[Index];
    if not Wrapper.Marked and GroupIsLive(FGroupRoots[Index]) then
    begin
      Tracer.MarkCell(Wrapper);
      Result := True;
    end;
  end;
end;

procedure TBindingContext.RegisterWrapper(var List: TBindingWrapperArray; var Count: Integer;
  Wrapper: TBindingWrapper);
begin
  if Count >= Length(List) then
    SetLength(List, Count * 2 + 16);
  List[Count] := Wrapper;
  Wrapper.RegistryIndex := Count;
  Inc(Count);
  FGroupRootsValid := False;
end;

procedure TBindingContext.UnregisterWrapper(var List: TBindingWrapperArray; var Count: Integer;
  Wrapper: TBindingWrapper);
var
  Index: Integer;
begin
  Index := Wrapper.RegistryIndex;
  if (Index < 0) or (Index >= Count) or (List[Index] <> Wrapper) then
    Exit;
  Dec(Count);
  List[Index] := List[Count];
  List[Index].RegistryIndex := Index;
  List[Count] := nil;
  Wrapper.RegistryIndex := -1;
  FGroupRootsValid := False;
end;

function TBindingContext.NodeWrapperCount: Integer;
begin
  Result := FNodeWrapperCount;
end;

function TBindingContext.IsInterface(InterfaceId, Ancestor: Integer): Boolean;
begin
  while InterfaceId >= 0 do
  begin
    if InterfaceId = Ancestor then
      Exit(True);
    InterfaceId := InterfaceParents[InterfaceId];
  end;
  Result := False;
end;

function TBindingContext.EnsureInterface(InterfaceId: Integer): TBindingClass;
begin
  Result := InterfaceClasses[InterfaceId];
  if Result.HostClass = nil then
    InterfaceInstaller(Self, InterfaceId);
end;

function TBindingContext.HostClassOf(InterfaceId: Integer): TJsHostClass;
begin
  Result := EnsureInterface(InterfaceId).HostClass;
end;

function TBindingContext.PrototypeOf(InterfaceId: Integer): TJsObject;
begin
  Result := EnsureInterface(InterfaceId).HostClass.Prototype;
end;

function IsCustomElementName(const Name: string): Boolean;
begin
  Result := (Pos('-', Name) > 0) and (Name <> '') and (Name[1] in ['a'..'z']);
end;

{ SVG 2: the svg element, the graphics elements (what is drawn, groups and
  links), and SVGElement for the rest. }
function SvgInterfaceOf(Name: TAtom): Integer;
begin
  case Name of
    AtomSvg:
      Result := InterfaceSVGSVGElement;
    AtomG, AtomPath, AtomRect, AtomCircle, AtomEllipse, AtomLine, AtomPolyline, AtomPolygon, AtomText, AtomTspan,
    AtomUse, AtomDefs, AtomImage, AtomForeignObject, AtomA:
      Result := InterfaceSVGGraphicsElement;
  else
    Result := InterfaceSVGElement;
  end;
end;

function TBindingContext.InterfaceForNode(Node: TNode): Integer;
var
  Atom: TAtom;
begin
  case Node.NodeType of
    NodeTypeElement:
      begin
        if TElement(Node).IsSvg then
          Exit(SvgInterfaceOf(Node.LocalNameAtom));
        if not TElement(Node).IsHtml then
          Exit(InterfaceElement);
        Atom := Node.LocalNameAtom;
        if (Atom < LongWord(Length(ElementInterfaces))) and (ElementInterfaces[Atom] >= 0) then
          Exit(ElementInterfaces[Atom]);
        if IsCustomElementName(TElement(Node).LocalName) then
          Exit(InterfaceHTMLElement);
        Result := InterfaceHTMLUnknownElement;
      end;
    NodeTypeText:
      Result := InterfaceText;
    NodeTypeCDataSection:
      Result := InterfaceCDATASection;
    NodeTypeComment:
      Result := InterfaceComment;
    NodeTypeProcessingInstruction:
      Result := InterfaceProcessingInstruction;
    NodeTypeDocumentType:
      Result := InterfaceDocumentType;
    NodeTypeDocumentFragment:
      if Node is TShadowRoot then
        Result := InterfaceShadowRoot
      else
        Result := InterfaceDocumentFragment;
    NodeTypeDocument:
      if TDocument(Node).IsHtmlDocument then
        Result := InterfaceHTMLDocument
      else if TDocument(Node).IsXmlDocumentObject then
        Result := InterfaceXMLDocument
      else
        Result := InterfaceDocument;
    NodeTypeAttribute:
      Result := InterfaceAttr;
  else
    Result := InterfaceNode;
  end;
end;

function TBindingContext.WrapObjectWithPrototype(Native: TObject; InterfaceId: Integer; Owned: Boolean;
  Prototype: TJsObject): TJsValue;
begin
  if (InterfaceClasses[InterfaceId].Flags and (InterfaceIndexed or InterfaceNamed)) <> 0 then
    Result := NewWrapper(IndexedWrapperClass, Native, InterfaceId, Owned, Prototype)
  else
    Result := NewWrapper(TBindingWrapper, Native, InterfaceId, Owned, Prototype);
end;

function TBindingContext.WrapObjectAs(WrapperClass: TBindingWrapperClass; Native: TObject; InterfaceId: Integer;
  Owned: Boolean; OwnerWrapper: TJsValue): TJsValue;
begin
  Result := NewWrapper(WrapperClass, Native, InterfaceId, Owned, PrototypeOf(InterfaceId));
  TBindingWrapper(JsAsObject(Result)).Owner := OwnerWrapper;
end;

function TBindingContext.NewWrapper(WrapperClass: TBindingWrapperClass; Native: TObject; InterfaceId: Integer;
  Owned: Boolean; Prototype: TJsObject): TJsValue;
var
  Wrapper: TBindingWrapper;
  Binding: TBindingClass;
begin
  Binding := EnsureInterface(InterfaceId);
  Wrapper := TBindingWrapper(FEngine.Realm.NewObjectOfClass(WrapperClass, Prototype, ocHost));
  if WrapperClass <> TBindingWrapper then
    Wrapper.ObjectFlags := Wrapper.ObjectFlags or ObjectExotic;
  Wrapper.HostClass := Binding.HostClass;
  Wrapper.NativeData := Native;
  Wrapper.RegistryIndex := -1;
  Wrapper.Owner := JsUndefined;
  if Owned then
    Wrapper.WrapperFlags := WrapperOwnsNative;
  if Native is TStandaloneEventTarget then
    TStandaloneEventTarget(Native).ScriptWrapper := Wrapper;
  Result := JsObjectValue(Wrapper);
end;

function TBindingContext.WrapObject(Native: TObject; InterfaceId: Integer; Owned: Boolean;
  OwnerWrapper: TJsValue): TJsValue;
begin
  if Native = nil then
    Exit(JsNull);
  Result := WrapObjectWithPrototype(Native, InterfaceId, Owned, PrototypeOf(InterfaceId));
  TBindingWrapper(JsAsObject(Result)).Owner := OwnerWrapper;
end;

function TBindingContext.WrapNode(Node: TNode): TJsValue;
var
  Wrapper: TBindingWrapper;
  InterfaceId: Integer;
begin
  if Node = nil then
    Exit(JsNull);
  Wrapper := StoredWrapper(Node);
  if Wrapper <> nil then
    Exit(JsObjectValue(Wrapper));
  InterfaceId := InterfaceForNode(Node);
  Wrapper := TBindingWrapper(JsAsObject(WrapObjectWithPrototype(Node, InterfaceId, False,
    PrototypeOf(InterfaceId))));
  Wrapper.WrapperFlags := WrapperIsNode;
  Node.Retain;
  StoreWrapper(Node, Wrapper);
  RegisterWrapper(FNodeWrappers, FNodeWrapperCount, Wrapper);
  NodeWrapped(Node);
  Result := JsObjectValue(Wrapper);
end;

function TBindingContext.WrapEvent(Event: TEvent): TJsValue;
var
  Wrapper: TBindingWrapper;
  InterfaceId: Integer;
begin
  if Event = nil then
    Exit(JsNull);
  Wrapper := StoredWrapper(Event);
  if Wrapper <> nil then
    Exit(JsObjectValue(Wrapper));
  InterfaceId := EventInterfaceOf(Event);
  Wrapper := TBindingWrapper(JsAsObject(WrapObjectWithPrototype(Event, InterfaceId, False,
    PrototypeOf(InterfaceId))));
  Wrapper.WrapperFlags := WrapperIsEvent;
  Event.Retain;
  StoreWrapper(Event, Wrapper);
  RegisterWrapper(FEventWrappers, FEventWrapperCount, Wrapper);
  Result := JsObjectValue(Wrapper);
end;

function TBindingContext.StoredWrapper(Native: TObject): TBindingWrapper;
var
  Found: TObject;
begin
  if FIsolatedWorld then
  begin
    if FIsolatedWrappers.TryGetValue(QWord(PtrUInt(Native)), Found) then
      Result := TBindingWrapper(Found)
    else
      Result := nil;
  end
  else if Native is TNode then
    Result := TBindingWrapper(TNode(Native).ScriptWrapper)
  else if Native is TEvent then
    Result := TBindingWrapper(TEvent(Native).ScriptWrapper)
  else if Native is TLiveRange then
    Result := TBindingWrapper(TLiveRange(Native).ScriptWrapper)
  else
    Result := nil;
end;

procedure TBindingContext.StoreWrapper(Native: TObject; Wrapper: TBindingWrapper);
begin
  if FIsolatedWorld then
    FIsolatedWrappers.Add(QWord(PtrUInt(Native)), Wrapper)
  else if Native is TNode then
    TNode(Native).ScriptWrapper := Wrapper
  else if Native is TEvent then
    TEvent(Native).ScriptWrapper := Wrapper
  else if Native is TLiveRange then
    TLiveRange(Native).ScriptWrapper := Wrapper;
end;

procedure TBindingContext.ForgetWrapper(Native: TObject);
begin
  StoreWrapper(Native, nil);
  if FIsolatedWorld then
    FIsolatedWrappers.Remove(QWord(PtrUInt(Native)));
end;

procedure TBindingContext.MakeIsolatedWorld;
begin
  FIsolatedWorld := True;
  if FIsolatedWrappers = nil then
    FIsolatedWrappers := TIdMap.Create;
end;

function TBindingContext.WrapRange(Range: TLiveRange; InterfaceId: Integer; Prototype: TJsObject): TJsValue;
var
  Wrapper: TBindingWrapper;
begin
  if Range = nil then
    Exit(JsNull);
  Wrapper := StoredWrapper(Range);
  if Wrapper <> nil then
    Exit(JsObjectValue(Wrapper));
  if Prototype = nil then
    Prototype := PrototypeOf(InterfaceId);
  Wrapper := TBindingWrapper(JsAsObject(WrapObjectWithPrototype(Range, InterfaceId, False, Prototype)));
  Wrapper.WrapperFlags := WrapperIsRange;
  Range.Retain;
  StoreWrapper(Range, Wrapper);
  Result := JsObjectValue(Wrapper);
end;

function TBindingContext.Singleton(Kind: TWindowSingleton): TJsValue;
begin
  Result := FSingletons[Kind];
end;

procedure TBindingContext.SetSingleton(Kind: TWindowSingleton; Value: TJsValue);
begin
  FSingletons[Kind] := Value;
end;

procedure TBindingContext.DocumentOpen(Target: TDocument);
begin
  RaiseDomError(InvalidStateError, 'document.open is not supported here');
end;

procedure TBindingContext.DocumentWrite(Target: TDocument; const Text: string);
begin
  RaiseDomError(InvalidStateError, 'document.write is not supported here');
end;

procedure TBindingContext.DocumentClose(Target: TDocument);
begin
end;

function TBindingContext.ReadyState(Target: TDocument): string;
begin
  Result := 'complete';
end;

function TBindingContext.Now: Double;
begin
  Result := GetTickCount64 - FTimeOrigin;
end;

procedure TBindingContext.SetTimeOrigin(Ticks: QWord);
begin
  FTimeOrigin := Ticks;
  FTimeOriginUnix := Round((LocalTimeToUniversal(SysUtils.Now) - UnixEpoch) * MSecsPerDay) -
    (Int64(GetTickCount64) - Int64(Ticks));
end;

function TBindingContext.CallPlatform(const Name: string; const Args: array of TJsValue): Boolean;
var
  Natives, Callback, Outcome: TJsValue;
begin
  Natives := FSingletons[SingletonPlatformNatives];
  if not JsIsObject(Natives) then
    Exit(False);
  Callback := FEngine.GetProperty(Natives, Name);
  if not JsIsCallable(Callback) then
    Exit(False);
  Result := CallFunction(Callback, JsUndefined, Args, Outcome, Name);
end;

function TBindingContext.PrototypeForConstruct(const Call: TBindingCall): TJsObject;
var
  Prototype: TJsValue;
begin
  Result := PrototypeOf(Call.InterfaceId);
  if not JsIsObject(Call.NewTarget) or (Call.NewTarget = JsObjectValue(HostClassOf(Call.InterfaceId).Constructor_)) then
    Exit;
  Prototype := JsAsObject(Call.NewTarget).GetValue(FEngine.Realm, FEngine.Realm.PrototypeKey);
  if Prototype = JsException then
    raise EBindingPendingException.Create('');
  if JsIsObject(Prototype) then
    Result := JsAsObject(Prototype);
end;

procedure TBindingContext.AdjustConstructedPrototype(Value: TJsValue; const Call: TBindingCall);
var
  Prototype: TJsObject;
begin
  Prototype := PrototypeForConstruct(Call);
  if JsAsObject(Value).Proto <> Prototype then
    JsAsObject(Value).SetPrototype(FEngine.Realm, Prototype);
end;

function TBindingContext.ConstructedObject(const Call: TBindingCall; Native: TObject): TJsValue;
begin
  try
    Result := WrapObjectWithPrototype(Native, Call.InterfaceId, True, PrototypeForConstruct(Call));
  except
    Native.Free;
    raise;
  end;
end;

function TBindingContext.ConstructedEvent(const Call: TBindingCall; Event: TEvent): TJsValue;
var
  Wrapper: TBindingWrapper;
begin
  try
    Result := WrapObjectWithPrototype(Event, Call.InterfaceId, False, PrototypeForConstruct(Call));
  except
    Event.Release;
    raise;
  end;
  Wrapper := TBindingWrapper(JsAsObject(Result));
  Wrapper.WrapperFlags := WrapperIsEvent;
  StoreWrapper(Event, Wrapper);
  RegisterWrapper(FEventWrappers, FEventWrapperCount, Wrapper);
end;

function TBindingContext.WrapTarget(Target: TEventTarget): TJsValue;
begin
  if Target = nil then
    Result := JsNull
  else if Target is TNode then
    Result := WrapNode(TNode(Target))
  else if Target = FWindow then
    Result := JsObjectValue(FEngine.GlobalObject)
  else if (Target is TStandaloneEventTarget) and (TStandaloneEventTarget(Target).ScriptWrapper <> nil) then
    Result := JsObjectValue(TBindingWrapper(TStandaloneEventTarget(Target).ScriptWrapper))
  else
    Result := JsNull;
end;

function TBindingContext.WrapperOf(Value: TJsValue): TBindingWrapper;
var
  Target: TJsObject;
begin
  Result := nil;
  if not JsIsObject(Value) then
    Exit;
  Target := JsAsObject(Value);
  if Target is TBindingWrapper then
    Result := TBindingWrapper(Target);
end;

function TBindingContext.Unwrap(Value: TJsValue; InterfaceId: Integer): TObject;
var
  Wrapper: TBindingWrapper;
begin
  Result := nil;
  if (Value = JsObjectValue(FEngine.GlobalObject)) or JsIsNullish(Value) then
  begin
    if IsInterface(InterfaceWindow, InterfaceId) then
      Result := FWindow;
    Exit;
  end;
  Wrapper := WrapperOf(Value);
  if (Wrapper = nil) or (TMethod(Wrapper.HostClass.Tracer).Data = nil) then
    Exit;
  if Wrapper.Binding.Context <> Self then
    Exit;
  if IsInterface(Wrapper.Binding.InterfaceId, InterfaceId) then
    Result := TObject(Wrapper.NativeData);
end;

function TBindingContext.TextValue(const Text: string): TJsValue;
begin
  Result := TextToJsValue(FEngine.Runtime.Heap, Text);
end;

function TBindingContext.NullableText(const Text: string; IsNull: Boolean): TJsValue;
begin
  if IsNull then
    Result := JsNull
  else
    Result := TextValue(Text);
end;

function TBindingContext.NodeValue(Node: TNode): TJsValue;
begin
  Result := WrapNode(Node);
end;

function TBindingContext.NewArray(const Values: array of TJsValue): TJsValue;
begin
  Result := FEngine.NewArray(Values);
end;

function TBindingContext.StringArray(const Values: array of string): TJsValue;
var
  Items: TJsValueList;
  Index: Integer;
  Mark: Integer;
begin
  Items := nil;
  SetLength(Items, Length(Values));
  Mark := FEngine.Runtime.PushRoot(JsUndefined);
  for Index := 0 to High(Values) do
  begin
    Items[Index] := TextValue(Values[Index]);
    FEngine.Runtime.PushRoot(Items[Index]);
  end;
  Result := FEngine.NewArray(Items);
  FEngine.Runtime.PopRoots(Mark);
end;

function TBindingContext.NodeArray(const Nodes: TNodeArray): TJsValue;
var
  Items: TJsValueList;
  Index: Integer;
begin
  Items := nil;
  SetLength(Items, Length(Nodes));
  for Index := 0 to High(Nodes) do
    Items[Index] := WrapNode(Nodes[Index]);
  Result := FEngine.NewArray(Items);
end;

function TBindingContext.NewDomException(const Name, Message: string): TJsValue;
var
  Data: TDomExceptionData;
begin
  Data := TDomExceptionData.Create;
  Data.Name := Name;
  Data.Message := Message;
  Result := WrapObject(Data, InterfaceDOMException, True, JsUndefined);
end;

function TBindingContext.ThrowDomException(const Name, Message: string): TJsValue;
begin
  Result := FEngine.Realm.Throw(NewDomException(Name, Message));
end;

function TBindingContext.ThrowFromException(Error: Exception): TJsValue;
var
  R: TJsRealm;
  Message: string;
begin
  R := FEngine.Realm;
  if Error is EBindingPendingException then
  begin
    if not R.HasException then
      R.ThrowTypeError('script error');
    Exit(JsException);
  end;
  if R.HasException then
    FEngine.Runtime.TakeException;
  if Error is EDomException then
  begin
    Message := Error.Message;
    if Copy(Message, 1, Length(EDomException(Error).ErrorName) + 2) = EDomException(Error).ErrorName + ': ' then
      Delete(Message, 1, Length(EDomException(Error).ErrorName) + 2);
    Result := ThrowDomException(EDomException(Error).ErrorName, Message);
  end
  else if Error is EBindingTypeError then
    Result := R.ThrowTypeError(Error.Message)
  else if Error is EBindingRangeError then
    Result := R.ThrowRangeError(Error.Message)
  else if Error is EScriptEnvironmentUnsupported then
    Result := ThrowDomException(NotSupportedError, Error.Message)
  else if Error is EJsError then
    Result := R.ThrowError(ekError, Error.Message)
  else
    Result := R.ThrowError(ekError, Error.ClassName + ': ' + Error.Message);
end;

{ Fires the ErrorEvent of an uncaught exception at the global (the
  platform's onReportException); True when a listener cancelled it. Not
  again for an exception thrown while one is being reported. }
{ Whether Value is an object of one of this window's worker realms (its
  prototype chain reaches that realm's Object.prototype): a worker's
  error, which is not the window's to report as an ErrorEvent. }
function TBindingContext.IsWorkerRealmValue(Value: TJsValue): Boolean;
var
  Walk: TJsObject;
  Index, Depth: Integer;
begin
  Result := False;
  if not JsIsObject(Value) or (Length(WorkerEngines) = 0) then
    Exit;
  Walk := JsAsObject(Value);
  Depth := 0;
  while (Walk <> nil) and (Depth < 64) do
  begin
    for Index := 0 to High(WorkerEngines) do
      if Walk = WorkerEngines[Index].Realm.Intrinsics[inObjectPrototype] then
        Exit(True);
    Walk := Walk.Proto;
    Inc(Depth);
  end;
end;

function TBindingContext.ErrorEventCancelled(Value: TJsValue): Boolean;
var
  Natives, Callback, Outcome: TJsValue;
  Mark: Integer;
begin
  Result := False;
  if FReportingException or FClosed or not FEngine.Realm.CanEnter or IsWorkerRealmValue(Value) then
    Exit;
  Natives := FSingletons[SingletonPlatformNatives];
  if not JsIsObject(Natives) then
    Exit;
  Callback := FEngine.GetProperty(Natives, 'onReportException');
  if not JsIsCallable(Callback) then
    Exit;
  FReportingException := True;
  Mark := FEngine.Runtime.PushRoot(Value);
  try
    if CallFunction(Callback, JsUndefined, [Value], Outcome, 'error event') then
      Result := Outcome = JsTrue;
  finally
    FEngine.Runtime.PopRoots(Mark);
    FReportingException := False;
  end;
end;

procedure TBindingContext.ReportException(Value: TJsValue; const Where: string; FireErrorEvent: Boolean);
var
  Text: string;
  Data: TObject;
begin
  Inc(FReportedExceptions);
  if FireErrorEvent and ErrorEventCancelled(Value) then
    Exit;
  Data := Unwrap(Value, InterfaceDOMException);
  if Data <> nil then
    Text := TDomExceptionData(Data).Name + ': ' + TDomExceptionData(Data).Message
  else
    Text := FEngine.ErrorText(Value);
  if Copy(Text, 1, 9) <> 'Uncaught ' then
    Text := 'Uncaught ' + Text;
  if Where <> '' then
    Text := Text + ' (' + Where + ')';
  Console('error', Text);
end;

procedure TBindingContext.ReportPendingException(const Where: string);
var
  Value: TJsValue;
begin
  if not FEngine.Runtime.HasException then
    Exit;
  Value := FEngine.Runtime.TakeException;
  FEngine.Runtime.Terminating := False;
  ReportException(Value, Where);
end;

{ The outermost entry arms the slow script watchdog (Web.Script.Watchdog):
  a script that runs too long - with the promise jobs it queues - is
  interrupted rather than freezing the page thread. }
procedure TBindingContext.EnterScript;
begin
  EnterPhase(PhaseScript);
  Inc(FCallDepth);
  Inc(FWatchedDepth);
  if FWatchedDepth = 1 then
    FWatchdogSlot := ArmScriptWatchdog(FEngine.Runtime);
end;

procedure TBindingContext.LeaveScript;
begin
  Dec(FCallDepth);
  try
    if FCallDepth = 0 then
      PerformMicrotaskCheckpoint;
  finally
    Dec(FWatchedDepth);
    if FWatchedDepth = 0 then
      if DisarmScriptWatchdog(FWatchdogSlot) then
        Console('error', 'A script ran longer than ' + IntToStr(ScriptRunLimitMilliseconds div 1000) +
          ' seconds and was stopped');
    LeavePhase;
  end;
end;

function TBindingContext.CallFunction(F, This: TJsValue; const Args: array of TJsValue; out Value: TJsValue;
  const Where: string): Boolean;
var
  Mark, Index: Integer;
  Runtime: TJsRuntime;
begin
  { A closed window's realm is not entered again. }
  if not FEngine.Realm.CanEnter then
  begin
    Value := JsUndefined;
    Exit(False);
  end;
  Runtime := FEngine.Runtime;
  Mark := Runtime.PushRoot(F);
  Runtime.PushRoot(This);
  for Index := 0 to High(Args) do
    Runtime.PushRoot(Args[Index]);
  EnterScript;
  try
    if Length(Args) = 0 then
      Value := FEngine.Realm.Call(F, This, nil, 0)
    else
      Value := FEngine.Realm.Call(F, This, @Args[0], Length(Args));
    Result := Value <> JsException;
    if not Result then
    begin
      Value := JsUndefined;
      ReportPendingException(Where);
    end;
  finally
    Runtime.PopRoots(Mark);
    LeaveScript;
  end;
end;

{ HTML 8.1.4.7 "notify about rejected promises": promises rejected with
  nobody to handle them at the end of a microtask checkpoint get an
  unhandledrejection event at the global, in a task (the platform's
  onUnhandledRejection queues it); one no listener cancels reaches the
  console (natives.reportUnhandledRejection). Without the platform the
  console line comes at once. A reported promise that gets a handler
  later goes to onRejectionHandled (the rejectionhandled event). }
procedure TBindingContext.ReportUnhandledRejections;
var
  Reasons, Promises, LateHandled: TJsValueList;
  Index, Mark: Integer;
  Queued: Boolean;
begin
  LateHandled := FEngine.TakeLateHandledRejections;
  if (Length(LateHandled) > 0) and not FClosed and FEngine.Realm.CanEnter then
  begin
    Mark := FEngine.Runtime.PushRoot(JsUndefined);
    try
      for Index := 0 to High(LateHandled) do
        FEngine.Runtime.PushRoot(LateHandled[Index]);
      for Index := 0 to High(LateHandled) do
        CallPlatform('onRejectionHandled', [LateHandled[Index]]);
    finally
      FEngine.Runtime.PopRoots(Mark);
    end;
  end;
  Reasons := FEngine.TakeUnhandledRejectedPromises(Promises);
  if Length(Reasons) = 0 then
    Exit;
  Mark := FEngine.Runtime.PushRoot(JsUndefined);
  try
    for Index := 0 to High(Reasons) do
    begin
      FEngine.Runtime.PushRoot(Reasons[Index]);
      FEngine.Runtime.PushRoot(Promises[Index]);
    end;
    for Index := 0 to High(Reasons) do
    begin
      Queued := not FClosed and FEngine.Realm.CanEnter and
        CallPlatform('onUnhandledRejection', [Promises[Index], Reasons[Index]]);
      if not Queued then
        LogUnhandledRejection(Reasons[Index]);
    end;
  finally
    FEngine.Runtime.PopRoots(Mark);
  end;
end;

procedure TBindingContext.LogUnhandledRejection(Reason: TJsValue);
var
  Handle: Integer;
  Text: string;
  Data: TObject;
begin
  { Its text may run script (an error's stack getter): kept meanwhile. }
  Handle := FEngine.Protect(Reason);
  try
    Data := Unwrap(Reason, InterfaceDOMException);
    if Data <> nil then
      Text := TDomExceptionData(Data).Name + ': ' + TDomExceptionData(Data).Message
    else
      Text := FEngine.ErrorText(Reason);
  finally
    FEngine.Unprotect(Handle);
  end;
  if Copy(Text, 1, 9) = 'Uncaught ' then
    Delete(Text, 1, 9);
  Console('error', 'Uncaught (in promise) ' + Text);
end;

procedure TBindingContext.PerformMicrotaskCheckpoint;
var
  Index: Integer;
  Again: Boolean;
begin
  if FCheckpointRunning or FDestroying then
    Exit;
  FCheckpointRunning := True;
  try
    { The frames' realms share the event loop's microtask queue. }
    repeat
      Again := False;
      while FEngine.PendingJobs > 0 do
      begin
        if not FEngine.Realm.RunJobs then
          ReportPendingException;
      end;
      for Index := 0 to High(FChildFrames) do
        if not FChildFrames[Index].FClosed and ((FChildFrames[Index].FEngine.PendingJobs > 0) or
          FChildFrames[Index].FCheckpointCleanup) then
        begin
          FChildFrames[Index].PerformMicrotaskCheckpoint;
          Again := True;
        end;
      for Index := 0 to High(WorkerEngines) do
        while WorkerEngines[Index].PendingJobs > 0 do
        begin
          Again := True;
          if not WorkerEngines[Index].Realm.RunJobs then
            ReportPendingException;
        end;
    until not Again;
    if FCheckpointCleanup then
    begin
      FCheckpointCleanup := False;
      CallPlatform('onCheckpointCleanup', []);
    end;
    ReportUnhandledRejections;
  finally
    FCheckpointRunning := False;
  end;
end;

procedure TBindingContext.RequestCheckpointCleanup;
begin
  FCheckpointCleanup := True;
end;

procedure TBindingContext.InvokeListener(Callback: TJsValue; Event: TEvent);
var
  EventValue, ThisValue, Handler, Value: TJsValue;
  Mark: Integer;
begin
  if not FEngine.Realm.CanEnter then
    Exit;
  EventValue := WrapEvent(Event);
  Mark := FEngine.Runtime.PushRoot(EventValue);
  try
    ThisValue := WrapTarget(Event.CurrentTarget);
    if JsIsCallable(Callback) then
      CallFunction(Callback, ThisValue, [EventValue], Value, 'event listener')
    else if JsIsObject(Callback) then
    begin
      Handler := GetProperty(FEngine.Realm, Callback, FEngine.Realm.Intern('handleEvent'));
      if Handler = JsException then
        ReportPendingException('event listener')
      else if not JsIsCallable(Handler) then
      begin
        { A worker's listener object: the worker's error, not the
          window's ErrorEvent. }
        ReportException(JsObjectValue(FEngine.Realm.NewError(ekType, 'handleEvent is not a function')), '',
          not IsWorkerRealmValue(Callback));
      end
      else
        CallFunction(Handler, Callback, [EventValue], Value, 'event listener');
    end;
  finally
    FEngine.Runtime.PopRoots(Mark);
  end;
end;

function TBindingContext.EventHandlerMap(Target: TEventTarget; CreateIfMissing: Boolean): TJsObject;
var
  Wrapper: TBindingWrapper;
  Value: TJsValue;
begin
  Result := nil;
  if Target = FWindow then
  begin
    if JsIsObject(FWindowHandlers) then
      Exit(JsAsObject(FWindowHandlers));
    if not CreateIfMissing then
      Exit;
    Result := FEngine.Realm.NewObject(nil);
    FWindowHandlers := JsObjectValue(Result);
    Exit;
  end;
  Wrapper := WrapperOf(WrapTarget(Target));
  if Wrapper = nil then
    Exit;
  Value := Wrapper.CachedValue(CacheSlotEventHandlers);
  if JsIsObject(Value) then
    Exit(JsAsObject(Value));
  if not CreateIfMissing then
    Exit;
  Result := FEngine.Realm.NewObject(nil);
  Wrapper.SetCachedValue(CacheSlotEventHandlers, JsObjectValue(Result));
end;

procedure TBindingContext.InvokeEventHandler(EventType: TAtom; Event: TEvent);
begin
  { Web.Script.EventHandlers overrides this in the script context. }
end;

initialization
  EventDestroyedHook := @EventGoing;
end.
