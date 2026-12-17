# Web engine: script bindings

<!-- summary: the DOM and window in front of libjavascript: WebIDL tables, wrappers, script contexts, memory pressure, frames, isolated worlds, platform scripts, forms, ranges, the CSSOM, shadow DOM, custom elements -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The DOM, loading and
navigation they work on are in [web-engine.md](web-engine.md).

## Script bindings

`Web.Bindings*` and `Web.Script*` give page scripts the DOM and the
window through libjavascript's embedding API (host classes; plus the
engine's object model for exotic objects and a weak processor of its
heap; libjavascript gained several realms per runtime and built-ins written
in JavaScript for them).

**Tables from WebIDL.** The interfaces are written in WebIDL
(`userland/lib/web/bindings/*.webidl`, close to the standards' text) and
`make-bindings.py` turns them into constant tables at build time
(`Web.Bindings.Tables.inc`: types, arguments, overloads, members,
interfaces, dictionaries, enums, the HTML element interface of each
local name) and, per file, the declarations of the routines its
`Web.Bindings.<File>` unit implements (`Node_appendChild`,
`Node_get_firstChild`, `Event_constructor` ...; mixin members are named
after the mixin and shared). A routine missing on either side does not
compile. The generator understands interfaces with inheritance, partial
interfaces, mixins and includes, dictionaries (flattened, inherited
members first and each level by name, as WebIDL reads them), enums,
callbacks, callback interfaces, typedefs, constants, attributes,
operations with overloads, optional arguments with defaults and variadic
ones, constructors, static members, getters, setters and deleters,
`iterable<>` and stringifiers; an interface with an indexed getter of
its own and no `iterable<>` iterates as an array (WebIDL: its
`@@iterator` is `%Array.prototype.values%`), so `for...of` over an
HTMLCollection or a NamedNodeMap works. Reflected attributes need no code: an
extended attribute names the content attribute and kind (`[Reflect]`,
`[Reflect=for]`, `[ReflectURL]`, `[ReflectEnum=(...)]` with
`[ReflectMissing]`/`[ReflectInvalid]`, `[ReflectDefault]`,
`[ReflectPositive]`), and `[LocalNames=(...)]` says which HTML elements
get an interface. Attributes of type EventHandler are event handlers,
also without code.

**The dispatcher** (`Web.Bindings.Dispatch`): every member becomes a
native function (or an accessor pair) whose data is its table row and
whose magic number is the declaring interface. The entry checks the
brand (a wrapper of the interface or a descendant, by the parent table;
the global object is the window), picks the overload by argument count,
converts the arguments with WebIDL's conversions (`Web.Bindings.Conversions`:
boolean, the integer types with modulo, `[EnforceRange]` and `[Clamp]`,
float and double, DOMString kept as WTF-8 and USVString made proper
UTF-8, ByteString, object, interface types, callback functions and
interfaces, dictionaries with defaults and required members, enums,
sequences through the iterator protocol, records, nullable types and
unions in the standard's order), calls the routine with a `TBindingCall`
(the converted values, this's native object) and turns Pascal exceptions
into script ones: EDomException becomes a DOMException (whose prototype
inherits from Error.prototype), EBindingTypeError and EBindingRangeError
TypeError and RangeError, EScriptEnvironmentUnsupported a
NotSupportedError. Attributes add `[SameObject]` (the value cached in a
slot of the wrapper), `[PutForwards]`, `[Replaceable]`, reflection
(`Web.Bindings.Reflection`: strings, URLs against the document's base
URL, booleans, the HTML rules for integers and floats with defaults,
enumerated attributes) and event handlers. Interfaces with indexed or
named getters (NodeList, HTMLCollection, NamedNodeMap, DOMTokenList,
DOMStringMap, CSSStyleDeclaration's indices) have exotic wrappers
(`Web.Bindings.Exotic`) answering the internal methods as WebIDL's legacy
platform objects do, with the named property visibility rules,
`[LegacyUnenumerableNamedProperties]` and `[LegacyOverrideBuiltIns]`.
Interface objects are made when first needed (a wrapper of the
interface, or a script reading its name), parents first; the window's
members are the global object's own and its prototype becomes
Window.prototype. Members are made on first use too
(`Js.LazyMembers`): each interface has a member table built once for
the process (`TInterfaceMemberTable`: operations, attributes, event
handlers, constants and stringifiers by name) that its prototype
carries, the window's on the global object, and the interface names a
table on the global object (`TInterfaceNameTable`) whose member makes
the interface; static members and constants go on the constructor at
once. A frame realm went from 1938 native functions and 1310 accessor
pairs (808 kB of script heap) to 782 and 567 (545 kB).

**Wrappers and lifetime** (`Web.Bindings.Context`). A wrapper is a
`TBindingWrapper` (a host object) whose native object is a node, an
event, an object a node owns (childNodes, children, classList,
attributes, dataset), or an object of its own (a static NodeList, a URL,
a TextDecoder):

- A node has one wrapper, made the first time script sees it and kept in
  the node's ScriptWrapper slot; the wrapper holds a reference to the
  node (Retain/Release), so a node lives at least as long as its wrapper.
  Events the same with TEvent's new reference count (an event freed
  while its wrapper lives leaves the wrapper without a native object
  instead of dangling).
- The node's slot does not keep its wrapper alive. Nodes keep wrappers
  alive by groups: a node's group is the root of its tree (the document
  for a connected node, the root of a detached subtree; an Attr is in its
  element's group, template contents in the template's). After the
  collector has marked from the roots, a weak processor finds the groups
  with a marked wrapper and marks every other wrapper of those groups,
  until nothing more is marked (each wrapper's group root is computed
  once per collection, the live groups are a hash set). The window's
  document wrapper is a root, so every wrapper of a connected node lives
  with its expandos, listeners and handlers as long as its node is in
  the document, and script never sees two wrappers of one node (WeakMaps
  keyed by nodes keep working).
- Cycles through the DOM need nothing special: a detached subtree whose
  wrappers refer only to each other (expandos, listeners closing over
  nodes) has no wrapper marked from outside, so its whole group dies in
  one collection; the wrappers' destructors release their nodes and the
  DOM's CollectGarbage, between tasks, frees the subtree. A dying node
  wrapper disables its node's script listeners, so the DOM never calls a
  dead function.
- Script listeners (`TScriptEventListener` in the DOM's listener lists)
  and event handlers are marked by their target's wrapper; the window's
  by the context's root provider, which also marks the wrappers of events
  being dispatched. Objects owned by a node keep their owner's wrapper
  (and so the node) alive.
- On x86-64 a node wrapper costs 152 bytes (the host object, a registry
  index, the [SameObject] slots made on demand and the owner value); a
  new window about 420 KB of script heap over the bare realm (the
  window's and the document's interfaces; the others when used).

**Interfaces.** EventTarget (with capture, once, passive, handleEvent
objects), Event, CustomEvent, UIEvent, MouseEvent, KeyboardEvent,
FocusEvent, InputEvent, CompositionEvent (`Web.Dom.UiEvents` has their
native classes for the input code), DragEvent; Node, Document, DOMImplementation, DocumentFragment,
DocumentType, CharacterData, Text, CDATASection, Comment,
ProcessingInstruction, Attr, Element with the ParentNode, ChildNode and
NonDocumentTypeChildNode mixins; innerHTML, outerHTML,
insertAdjacentHTML; querySelector, querySelectorAll, matches and closest
through libcss's parser and matcher (`Web.Bindings.Selectors` has a
small element adapter, to be merged with the style system's; parsed
selectors are cached); HTMLElement and about seventy element interfaces,
mostly reflection, with click() and its checkbox activation, focus
events, dataset, style (`Web.Bindings.Style`: CSSStyleDeclaration over
the style attribute with libcss's declaration parser and serializer;
the CSS properties are accessor pairs on CSSStyleProperties.prototype
under their camel-cased, dashed and webkit-cased names, as CSSOM has
them, made on first lookup from one member table for the process,
`Web.Bindings.CssProperties`), the hyperlink URL parts,
form controls' value and checkedness with their dirty flags, radio
groups, select and option selectedness, constraint validation basics,
form.elements and GET submission (`Web.Bindings.FormControls`); NodeList,
HTMLCollection, HTMLOptionsCollection, NamedNodeMap, DOMTokenList,
DOMStringMap, DOMException; Window (window, self, document, location,
history, navigator, the prompts, viewport metrics, origin, atob, btoa,
the timers, structuredClone, getComputedStyle), Location (its setters navigate),
History and Navigator; TextEncoder and TextDecoder over libweb's decoders
(fatal, ignoreBOM, streaming); URL and URLSearchParams over libhttp's
`Url.*`; MutationObserver and MutationRecord. console and queueMicrotask
are libjavascript's (console output goes to the context's
OnConsoleMessage).

**Named access** (`Web.Bindings.NamedAccess`, `Web.Dom.NamedElements.inc`).
The document keeps a name map beside its id map: its connected embed,
form, iframe, img and object elements under their name, and object
elements (and img elements that have a name) under their id, kept up to
date as elements connect, disconnect and change their id or name.
`window.foo` (the named properties object, `Web.Bindings.WindowNames`)
answers from both maps: any element by id, embed, form, img and object
by name (an iframe's name is its window, an own property of the
window). `document.foo` is HTMLDocument's named getter
([LegacyOverrideBuiltIns], so `<form name=title>` hides document.title,
as in other browsers; a single iframe gives its window). Several
elements by one name are a live HTMLCollection. The document wrapper is
then a legacy platform object that is asked about every property it is
read for: a 4096-bit filter of the names the document ever had, by the
hash libjavascript keeps on each key, turns most reads away without a
call. A form's named getter gives its controls by id or name (a
RadioNodeList with value for several, also from
HTMLFormControlsCollection.namedItem), then its img elements, and its
indexed getter its controls; the form's control list is kept until the
DOM changes, as script reads form members in bursts. Not done: a form's
past names map.

**MutationObserver** (`Web.Bindings.MutationObservers`) takes the
document observer's records: registrations (an observer, a node, the
options; transient ones for removed nodes of observed subtrees until the
next notification) are matched on the target's inclusive ancestors and
each interested observer gets its record, with the old value if one of
its registrations asked; the first record queues the mutation observer
microtask as a libjavascript job.

**Scripts** (`Web.Script.Context`). `TScriptContext` is the window: it
installs the interfaces, observes the document (event handler content
attributes, script elements, mutation observers), and is the parser's
script host (`TParserScriptHost`). Script elements go through
`PrepareScript`, the standard's "prepare the script element" (type and
language checks, already started, parser-inserted, nomodule scripts run
because modules do not exist yet): inline classic scripts run at once,
external ones go to the environment with their mode (parser-blocking
ones pause the parser). It runs at the parser's script end tags and for
script elements that become connected or get their text while
connected (not innerHTML's, whose scripts are marked already started).
`ExecuteClassicScript(Source, Url, Element)` runs a script with
document.currentScript set, reports an uncaught exception to the
console with the file and line ("page.html (inline script 3)"), fires
an external script's load event, and leaves through the microtask
checkpoint (the job queue, mutation observers included; at script depth
0 only, as in "clean up after running script").
The outermost entry into script (`EnterScript`, module evaluation too)
arms the slow script watchdog (`Web.Script.Watchdog`) until it is back
out after the microtask checkpoint: a page's scripts run on the page
thread, the GUI thread in a web view, so a script that never ends would
freeze the window. One thread for the process sleeps while nothing is
armed and otherwise checks every 100 ms; an entry armed longer than
`ScriptRunLimitMilliseconds` (10 s; the display server calls a window
"Not responding" after 5) gets the engine's `InterruptRequested` set,
again on every check while it stays armed, so the interpreter ends the
script at its next backward jump or call with an uncatchable
termination, and the promise jobs it queued end the same way; the
console says the script was stopped, and the page's next scripts run as
usual (WebScriptTest checks a loop, one inside try, promise jobs queueing
each other and a looping timer callback). A page's script heap (its
window, frames and workers share one) is limited too:
`ContextHeapLimit` (1 GiB, or five eighths of a content process's
memory limit) is the engine's `MemoryLimit`, and a script still needing
more after a collection ends with an uncatchable "Out of memory" error
on the console instead of the process growing until the system runs
out; the page's later scripts run once the memory is let go.

**Memory pressure** (`Web.MemoryPressure`). A content process knows its
limit (`ProcessMemoryLimit`) and how much it has committed
(`ProcessMemoryQuery`: the kernel's commit charge in the OS, else what
the heap holds from the system). A page full of ad frames can need more
realms than fit, so past three eighths of the limit new frame documents
start without scripts (as a frame sandboxed without allow-scripts:
their markup shows) and past half frames navigate no more (they keep
their empty initial document); the top-level document always loads and
runs its scripts. The first of each is logged (`[memory] new frames
start without scripts: N of M MiB in use`); webbrowse has
`--memory-limit MIB` and prints the counts with `-m`. Like a browser's
heavy ad intervention it is a resource limit, not a judgment of the
frames. A removed frame's realm is freed with it (the WebAssembly agent
keeps a closed realm's data only while its global object is reachable,
`TWasmRealmData.Closed`). document.cookie of a frame reads and writes
under its top-level site's partition and is same-site only without a
cross-site ancestor (`DocumentCookieAccessFor`; `TFetchClient.
CrossSiteAncestry`, set as frames commit). document.write goes to
the active parser at its insertion point (the parser now saves the old
insertion point and limit of nested scripts and writes, so scripts
written by scripts write in the right place). Outside the parser
document.open empties the document and starts a script-created parser
that document.write feeds and document.close finishes (readyState,
DOMContentLoaded and load follow; its scripts run in that document's
window even under a loader): an iframe's about:blank document written
by its parent, as DuckDuckGo does to follow some links; a write after
loading opens the document anew, as in other engines. Script elements
made by script are "force async" (`ElementStateForceAsync`, set when
the element is made; the parsers clear it, and so do the async
attribute and setter), so `script.async` is true for them, as ad
loaders check before choosing document.write. While an external
classic script or a module runs, the context's
ignore-destructive-writes counter is up and a document.write that
would reopen a finished document is ignored with a warning (an ad
script used to wipe britannica.com's article this way). A pending
parsing-blocking script, once fetched, runs with the parser's
insertion point at its place and the script nesting level raised
(`THtmlParser.BeginPendingScript`, `EndPendingScript`), so what it
writes lands right after it, as for inline scripts. In a document that
document.open gave a script-made parser, external scripts it writes are
fetched through the page's loader (`FetchClassicScript` of the page
and frame environments) and block that parser until they ran
(`ClassicScriptFetched`); its module and import map scripts go to the
loader as scripts inserted outside the parser
(`TScriptEnvironment.PrepareOpenedScript`: modules run in order once
their graphs are in, an import map is added at once); document.open
also gives the document the
URL of the document whose script called it (relative URLs written into
an about:blank frame resolve against its opener). Event handler IDL
attributes and content attributes (`Web.Bindings.EventHandlers`) keep
their functions in the target wrapper's handler slot; a content
attribute is compiled as the body of `function on<type>(event)` (made
inside with statements over the document, the form owner and the element,
the handler's scope chain) when first needed and again after it changes; each target registers one
listener per handler type, keeping its place among the listeners;
returning false cancels. `ParseDocument(Html)` parses a whole page with
its scripts, then fires readystatechange, DOMContentLoaded and the
window's load event.

**What the rest of the engine provides** (`Web.ScriptEnvironment`): the
loader and the event loop subclass `TScriptEnvironment` and pass it to
the context. Hooks they implement (a hook left alone raises
EScriptEnvironmentUnsupported, a NotSupportedError for scripts; the
timers are removed from the window unless `SupportsTimers`):

- `SupportsTimers`, `StartTimer(Context, Id, Milliseconds, Repeating)`,
  `StopTimer`: the loop calls `TScriptContext.FireTimer(Id)` as a task
  when due (the context keeps the handlers, arguments and nesting).
- `FetchClassicScript(Context, Element, Url, Charset, Mode)`: fetch, then
  `ExecuteClassicScript` (or `ScriptFetchFailed`) in the mode's order;
  after a parser-blocking one, `Parser.Resume`.
- `LocationHref`, `Navigate(Url, ReplaceEntry)`, `Reload`,
  `HistoryLength`, `HistoryGo`, `HistoryChangeUrl` (pushState and
  replaceState; the context changes document.URL and keeps the state).
- `Alert`, `Confirm`, `Prompt`; `ViewportWidth`, `ViewportHeight`,
  `DevicePixelRatio`; `GetCookies`, `SetCookie`; `UserAgent`, `Language`.
- The loader drives a page in pieces with `BeginParsing(Parser)`,
  `FinishParsing` (interactive, DOMContentLoaded) and `DocumentLoaded`
  (complete, load), and calls `PerformMicrotaskCheckpoint` after each
  task it runs.

**Scripts in loaded pages** (`Web.Script.PageScripting`): a page's
`TPageScriptExecutor` (the loader's `TScriptExecutor`, made by the web
view for its page) and its `TPageScriptEnvironment` join the two sides.
The loader tells its executor when a document starts, stops (aborted:
being left) and goes (`DocumentStarted`, `DocumentStopped`,
`DocumentFreed`, virtual hooks of `TScriptExecutor` called by
`TDocumentLoader`), and the executor makes the document's
`TScriptContext` with the loader's `TWebWindow` as the window (a binding
context takes a window event target now; without one it makes its own),
so the loader's events (DOMContentLoaded, load, pageshow) and the
page's listeners and `on...` handlers meet. The loader prepares,
fetches and orders script elements (parser-blocking, deferred, async,
script-inserted in order, modules) and hands each to `ExecuteScript`;
the context does not prepare scripts itself (`PreparesScripts` False)
and document.readyState is the document's (`ReadyStateFromDocument`).
While a parser-inserted script runs, document.write goes to the loader's
parser (`AttachParser`). Module scripts run through the engine's
`EvaluateModule` with a resolver (specifiers against the importing
module's URL; bare ones through the document's import maps,
`Web.Script.ImportMaps`: imports, "/"-ending prefixes (for bare
specifiers and special URLs only), scopes with the most specific
covering the referrer first ("" is the map's base URL), null entries
blocking a specifier, maps merged as they arrive with entries already
there kept and a later entry of the same map replacing an earlier one;
the resolved module set: a later map drops entries that would change a
resolution already made; the integrity section, used for imports and
for a module script without an integrity attribute; an external or
whitespace-typed import map is none (error, or ignored);
the JSON read with the engine's JSON.parse; an inline module's
specifiers, scope matching and import.meta.url use the document's base
URL when it ran, kept per module key; `TJsEngine.StartModule` gives
the evaluation's promise and a Started promise (settled once the graph
loaded and evaluation began, as HTML has it: a top-level await does not
hold it), and the platform's `onModuleScriptSettled` fires the
element's events from them (the document's load event waits for them):
error when the graph could not be fetched, else load for an external
script once it started, with a parse or resolution error or a throw
before any await reported at the window first; a later throw is
reported when the evaluation rejects) and a fetcher
that asks the loader (`TScriptScheduler.FetchScript`: CORS, UTF-8, a
JavaScript or JSON MIME type, the map's integrity, the importing
module as referrer and the referrerpolicy of the graph's script
element, kept per module key like its nonce), one
pair per context. The loop's microtask checkpoint runs every live
context's jobs. The environment: timers as the loop's delayed tasks
grouped by context (they stop with its document); location; navigation
with the page as its source; history.go as a history traversal task;
pushState and replaceState through `TNavigable.ChangeUrlFromScript` (a
new entry of the same document, or the current one); prompts as events
(`OnAlert`, `OnConfirm`, `OnPrompt`: the web view's page waits while a
dialog is open); the console (`OnConsoleMessage`); the viewport and
pixel ratio from the resource sink's media environment; document.cookie
through the network context's jar (HttpOnly cookies neither read nor
replaced); the user agent and language. Because the bindings' units use
each other in a cycle, libweb is compiled a second time from
`Web.Script.PageScripting`, so programs that use them find consistent
units. querySelector, matches and closest match through the style
system's element adapter (`Web.Style.Adapter`), so script sees the
hover, active and focus states the web view sets.

**What a page's documents keep** is in docs/architecture/web-memory.md,
"Per-document costs".

**Nested windows (iframes)** (`Web.Script.Frames`). An iframe element
that becomes connected in a scripted document gets a window of its own:
a `TScriptContext` made with `CreateFrame`, whose engine is another
realm in the parent's runtime (`TJsEngine.CreateSharing`). Objects and
functions pass freely between the realms, and each function runs in the
realm it was made in (libjavascript dispatches calls on a function's
`Realm`; a built-in made in a frame creates its objects there, an
`Array` species of another realm makes an array of the current one).
The first document is about:blank (html, head and body, the parent's
origin and cookies) or the srcdoc markup parsed with its scripts; the
iframe's load event fires then. contentWindow, contentDocument,
window.parent, top, frameElement and length follow; removing the
element closes the window (`Close`: its realm stops being a root and is
detached; what the parent kept still works, running in the caller's
realm). A closed context is never entered again: its listeners on any
target are disabled (it is no longer a live listener owner; the
window's lose their callbacks), its timers are freed, and CallFunction,
event handlers, timers and scripts check `CanEnter` first (WebScriptTest
frames-closing.js). The document and nodes of a removed frame stay
usable while the page holds them: a closed window's interface functions
run in the caller's realm, so the dispatcher lets the closed frame's
own context unwrap its wrappers and global (`ClosedContextOf` in
`Web.Bindings.Dispatch`), and a collection marks a closed window's
realm (its host classes and intrinsics, `TJsEngine.MarkDetached`)
while its global or one of its node or event wrappers is reachable
(`ClosedRealmKept`); its `window.closed` is true and its document's
defaultView null. Frames are freed with their top-level context, after its engine
(their cells live in its runtime); one freed early (its constructor
failed, out of memory) takes itself out of its parent's list first. `TFrameEnvironment` forwards timers,
prompts, cookies, storage, fetches and the user agent to the parent's
environment. That is the script-only path (an environment that does not
manage frames: tests, `ParseDocument`); a page's frames are child
navigables (below).

**Isolated worlds** (`Web.Script.IsolatedWorlds`). A script context
over a page's document and window whose globals, built-ins and DOM
wrappers are its own, as browsers give extensions' content scripts (the
content blocker runs uBO's isolated-world scriptlets there).
`TScriptContext.CreateIsolatedWorld(Page)` makes a realm in the page's
engine (`TJsEngine.CreateSharing`, one heap) that is not one of its
frames; `IsolatedWorldOf(Page)` makes or finds the page's one world and
`RunInIsolatedWorld` runs code in it. The world keeps its wrappers of
nodes, events and ranges in a map of its own (`StoredWrapper`,
`StoreWrapper` and `ForgetWrapper` in `Web.Bindings.Context`: the
objects' ScriptWrapper slots stay the page's), so what the page sets on
a prototype or a node's wrapper is not seen there and the other way
round, while changes to the DOM are seen by both. Listeners of both
worlds are called for the same events, each in its realm with its own
event object; an event freed while a world's wrapper of it lives clears
that wrapper too. The world's timers and mutation observers work (its
timers live as long as its page's world: `IsLiveContext`); its document
observer hears only what its mutation observers want, so it runs no
script elements, compiles no event handler attributes and fires no
slotchange or selectionchange. It gets no style sheet objects and no
canvas rendering contexts (their one wrapper slot is the page's), and
its requestAnimationFrame callbacks do not run. The page's context frees
its worlds after its engine, as it frees its frames (their wrappers are
cells of its heap). A frame's world shares the frame's window: when the
frame's document goes (`DetachWindow`, then `Close`) the world's
listeners on the old window are dropped, it shares the frame's new
window, and it is closed with the frame (no longer a root provider, its
timers stopped). Before, the world kept marking the listeners of the
freed window, and the collector faulted: YouTube with the content
blocker's isolated-world scriptlets got InternalErrors from every
script after a few seconds. A world's WebAssembly agent is its page's
top-level window's (`AgentContextOf` in `Web.Script.WasmAgents`), not
one of its own whose heap went first. `make web-load-test` (`WebLoadTest
isolated` alone) checks both.

**Frames of a page** (`Web.Navigation.Navigables.Frames.inc`,
`Web.Navigation.FramePolicy`, `Web.Script.FrameNavigables`,
`Web.Bindings.CrossOrigin`, `Web.Frames.Views`). Each `<iframe>` and
`<frame>` that becomes connected in a navigable's active document gets a
child `TNavigable` (`CreateChild`) at once - the loader's observer
reports frame elements (`OnFrameInserted`, `OnFrameChanged` for src,
srcdoc and name, `OnFrameRemoved`) - with an initial about:blank
document of the parent's origin, so contentWindow works right after the
insertion; then the iframe's attributes are processed as the HTML
Standard says: srcdoc navigates to about:srcdoc in a task, src to its
URL against the parent's base URL (about:blank at the first insertion
only fires load, at once), `loading=lazy` waits for the parent's load
event, a URL of an ancestor's document or a ninth level is not loaded.
The navigation request is the parent document's (its client: origin,
referrer and policy, the top-level site that SameSite cookies are
judged by), destination iframe or frame, the element's referrerpolicy;
a response that X-Frame-Options (DENY, SAMEORIGIN against every
ancestor) or an enforced CSP `frame-ancestors` (which decides when
present) keeps out shows an error page. The sandbox attribute as it is
at each navigation: without allow-scripts the document gets no script
executor, without allow-same-origin an opaque origin (no cookies, no
storage), without allow-modals no prompts; nested frames keep their
ancestors' restrictions; `allow` is kept, not enforced. While a child
loads it delays its parent's load event (lazy ones do not); when its
document has loaded, load fires at the element. Documents carry their
origin when it is not their URL's (`TDocument.OriginText`,
`Web.Origins`: about:blank and srcdoc documents their creator's, opaque
ones stable per document). A navigation while the child or its parent
is still loading replaces the child's entry; a later one adds one to
the child's history and one naming the child (`FrameId`, `FrameIndex`)
to the top-level history, the joint session history: Back and Forward
over such entries traverse the child (`TraverseFrames`), history.length
and history.go in a frame are the joint history's. The element leaving
or its document being unloaded detaches the child at once (loading
stopped, its windows closed, its rendering withdrawn) and frees it in a
later task. `ChooseNavigable` gives a link's or form's target (_self,
_parent, _top, a frame's name; nil for _blank or an unknown name, a new
tab).

A child document's script context is made by the page's executor with
`CreateFrame` in a realm of its parent's engine and the child's window
(`TNavigableFrameEnvironment`: the page's environment for timers,
cookies, storage, fetches and prompts with the frame's own context, the
child navigable for location, navigation, pushState, the viewport and
media queries, a `TFrameScriptLayout` for geometry). Cross-origin frames
share the heap too (one runtime per page: objects cannot be passed
between heaps, and postMessage's source, frames[i] and parent stay plain
references); what keeps origins apart is that a window's global object
is never handed to script of another origin: contentWindow, parent,
top, frames[i] and a message's source go through `WindowValueFor`,
which gives a cross-origin view (`TCrossOriginWindowView`, an exotic
object of the asking realm, cached per pair) answering only window,
self, frames, top, parent, opener, closed, length, the frames by index,
location (a view whose href may be set and replace() called),
postMessage, close, focus and blur, undefined for then and the three
symbols, a SecurityError for anything else; contentDocument and
frameElement are null across origins. postMessage through a view calls
the target's own and turns its exceptions into the caller's realm's.
MessagePorts go between realms of any origins without carrying their
realm: the receiving realm's postMessage asks the caller's realm (the
native `exportPorts`, its `CallerRealm`'s platform callback) for
endpoints of the transferred ports, frozen objects without a prototype
whose functions clone what they are given into their own realm; the
sending port stays behind as a relay and the receiver gets a port of
its own realm (`platform/60-messaging.js`). Within one realm a
transferred port is replaced by a new object and the old one is dead
(a second transfer is a DataCloneError). Workers' and ports' own
postMessage carry ports too. reCAPTCHA needs both: its anchor frame
talks to its worker and to the page through ports, and timed out after
5 and 15 s showing "Could not connect to the reCAPTCHA service" when
they did not arrive (on the host as well as in QEMU: webbrowse quit
before the timeouts). Frames are also found by name: window[name] and
frames[name] (`UpdateFrameIndices` defines them below the window's own
properties; cross-origin views answer them), which reCAPTCHA's challenge
frame uses to reach its anchor. The open frames in tree order
(`TBindingContext.FrameAt`) are kept while the DOM and the frames are
as they were, and a name is looked for among them unsorted unless
several frames share it: britannica.com's measurement script reads its
ad frames' windows by name, and sorting them on every read held one of
its tasks for ten seconds. A frame's window
is closed when its document is left (contentWindow is then the next
document's) and freed with its top-level context. The global object's
index properties follow its frames (`UpdateFrameIndices`). A
sandboxed frame without scripts has no window object (frames.length
does not count it).

Rendering: `TLayoutResourceSink.CreateChildSink` gives each child a
rendering sink and a `TFrameView` (its navigable observer): per
document a `TDocumentLayout` and `TDocumentPainter`, registered in the
parent document's resources under the element as a `TEmbeddedContent`
(`Web.Layout.EmbeddedContent`). The parent's layout gives it the
frame's content box (300 by 150 without a ratio by default; width,
height, CSS, the UA sheet's 2px inset border, `frameborder=0`) and its
scale (zoom and DPI inherited) and brings it up to date after its own
layout; its paint version includes the frames'. The builder emits a
`diFrame` item and the raster asks the frame to paint itself into the
visible part of its box (`PaintShifted`: the view's `ShiftX`/`ShiftY`),
with a thin scroll bar when the document overflows (not with
`scrolling="no"`). `HitTestThroughFrames` descends into frames and
`DocumentViewportOrigin` says where a frame's viewport is. With a null
sink (tests) children load without views.

**Workers** (`platform/65-workers.js`, `Web.Script.NativeWorkers`).
`new Worker(url)` fetches the script and runs it in a bare realm of the
window's runtime (its own built-ins, no DOM: `TBindingContext.
WorkerEngines`, whose jobs run at the window's checkpoints) on the
window's thread. The scope has self, location, navigator, name,
postMessage, close, the listener methods and onmessage, and the
window's timers, fetch, crypto, performance, console, encoders, URLs,
blobs, streams and messaging classes; messages are structured clones in
tasks; uncaught errors fire error at the Worker. importScripts cannot
wait for a fetch on this thread: one with scripts not yet fetched stops
the worker's script, fetches them (through fetch(), so CORS applies) and
runs the script again from the start in a new scope (reCAPTCHA's
webworker.js is one importScripts line).

**Platform scripts** (`Web.Script.Natives`, `userland/lib/web/platform/*.js`).
Interfaces that are mostly object juggling and promises over a few engine
services are written in JavaScript: `make-bindings.py` turns the files
into `Web.Script.PlatformSources.inc`, and every window runs them in file
name order, as built-ins (`TJsEngine.EvaluateSharedBuiltin`: their
functions read as `function f() { [native code] }`). Their text is
decoded once for the process and shared: each realm's source cell keeps
a reference (`TJsSource.SharedText`) that neither the cell's size nor the
heap's accounting counts (a page with 300 ad frames had spent a third of
its script heap on copies). Each is a function of the
natives object, the global object and a shared `internal` object;
classes come out WebIDL-like (`internal.finishInterface`: accessors and
methods on the prototype, a toStringTag, "Illegal constructor" for
interfaces script cannot make). The natives are Pascal routines of the
window's context (a guarded table: a Pascal exception becomes a script
error) over `TScriptEnvironment`:

| File | What it gives |
|---|---|
| 00-base | the helpers; event handler attributes of platform interfaces; ProgressEvent |
| 10-performance | Performance (now, timeOrigin, timing, navigation, entries, marks, measures), PerformanceObserver, PerformanceNavigationTiming from the loader's moments |
| 20-storage | Storage, localStorage and sessionStorage: a proxy over the environment's `TWebStorageArea` (named properties, `in`, Object.keys, the 5 MiB quota) |
| 30-window | Image, Option and Audio factories; requestAnimationFrame at the window's rendering opportunities (a 16 ms beat without them); requestIdleCallback; Screen (with availLeft/availTop/left/top at 0); the bar props (locationbar, menubar, personalbar, scrollbars, statusbar, toolbar: BarProp, visible); opener (null, replaceable); matchMedia with change events; the CSS namespace (supports through libcss, escape); Crypto (getRandomValues, randomUUID, subtle.digest with libcryptography); navigator plugins, mime types, permissions, sendBeacon |
| 31-user-activation | UserActivation and navigator.userActivation; `internal.hasTransientActivation`, `hasStickyActivation` and `consumeUserActivation` for the gated APIs (see "User activation") |
| 32-device | navigator.deviceMemory (Device Memory) and navigator.keyboard (Keyboard, KeyboardLayoutMap: Keyboard Map and Keyboard Lock), secure contexts only, from `Web.DeviceInfo` (natives in `Web.Script.NativeDevice`). `Web.DeviceInfo` also gives navigator.hardwareConcurrency the machine's logical processor count (`ProcessorCountQuery`: the system information call in the web content process, /proc/cpuinfo in webbrowse). The runtime's TThread.ProcessorCount answered 1 there |
| 33-clipboard | the Async Clipboard API: navigator.clipboard (Clipboard: readText, writeText, read, write) and ClipboardItem (getType, supports) over the system clipboard (`ReadClipboard`/`WriteClipboard` environment hooks, natives in `Web.Script.NativeClipboard`); every call needs transient activation, read and write carry text/plain; clipboard-write is granted in Permissions; secure contexts only |
| 34-cookie-store | the Cookie Store API: window.cookieStore (CookieStore: get, getAll, set, delete; CookieChangeEvent, onchange) over the document's cookie getter and setter, with the specification's checks of names, values, domains, paths and expiry; changes the page makes are noticed and fired in a task; secure contexts only |
| 35-fonts | FontFace, FontFaceSet, document.fonts (settled at once: style sheets' fonts are the loader's) |
| 36-crypto-encoding | Web Cryptography's key formats: base64url for JSON Web Keys, the DER of SubjectPublicKeyInfo, PKCS #8, RSAPublicKey, RSAPrivateKey, ECPrivateKey and RFC 8410's curve keys (see "Web Cryptography") |
| 37-readable-streams | the Streams Standard's readable side, by its abstract operations: ReadableStream (default and byte streams, getReader with BYOB mode, tee of both kinds, async iteration, ReadableStream.from), ReadableStreamDefaultReader, ReadableStreamBYOBReader (read with min), ReadableStreamDefaultController, ReadableByteStreamController (autoAllocateChunkSize, pending pull-intos), ReadableStreamBYOBRequest (respond, respondWithNewView; buffers move by ArrayBuffer transfer), ByteLengthQueuingStrategy, CountQueuingStrategy; the operations other scripts use are in `internal.streams` |
| 38-writable-streams | WritableStream, WritableStreamDefaultWriter, WritableStreamDefaultController (signal, error) with the erroring/abort states and backpressure; ReadableStream's pipeTo and pipeThrough (preventClose/Abort/Cancel, an abort signal) |
| 39-transform-streams | TransformStream (writable and readable strategies, cancel) and TransformStreamDefaultController (enqueue, error, terminate) |
| 40-streams-blobs | TextDecoderStream and TextEncoderStream; the stream helpers fetch uses (streamOfBytes, readAllBytes); Blob, File, FileReader, blob: URLs; FormData |
| 42-crypto-keys | CryptoKey (its algorithm and usages cached objects), the algorithms registered for each operation and the normalization of an AlgorithmIdentifier into its dictionary |
| 43-crypto-secret-keys, 44-crypto-key-pairs | the algorithms: AES-CTR, AES-CBC, AES-GCM, AES-KW, HMAC, HKDF, PBKDF2; RSASSA-PKCS1-v1_5, RSA-PSS, RSA-OAEP, ECDSA, ECDH (P-256, P-384, P-521), Ed25519, X25519 |
| 45-subtle-crypto | SubtleCrypto (crypto.subtle): every method, each failure a rejected promise |
| 50-fetch | AbortController and AbortSignal (abort, timeout, any as a dependent signal over flattened sources), Headers (guards, forbidden names), Request, Response (the body mixin, clone with tee), fetch(), XMLHttpRequest (all response types; synchronous requests too) |
| 51-scheduling | Prioritized Task Scheduling (see "Task scheduling"): window.scheduler (postTask, yield), TaskController, TaskSignal (priority, any), TaskPriorityChangeEvent |
| 53-url-pattern | URLPattern (the URL Pattern Standard): the tokenizer, the pattern parser and its regular expressions, canonicalization of each component through the URL parser, the constructor string parser, test and exec, hasRegExpGroups, ignoreCase |
| 54-structured-clone | structuredClone and the clone postMessage makes within a heap (HTML StructuredSerializeWithTransfer): primitives, arrays, objects, wrapper objects, Date, RegExp, Map, Set, errors by name, DOMException, ArrayBuffer (resizable too; transferred ones copied, then detached), typed arrays and DataView over the cloned buffers, Blob, File, the hooks of other files (`internal.cloneHooks`); a MessagePort is transferred only when it is in the transfer list, and one the message refers to that is not is a DataCloneError (`internal.cloneTransferring`) |
| 55-serialization | StructuredSerialize to text and back, for values going to another heap (worker agents, BroadcastChannel, message links): primitives, arrays, objects, the wrapper objects, Date, RegExp, Map, Set, errors, ArrayBuffer, typed arrays and DataView, Blob, File, transferred ports |
| 57-webassembly | the WebAssembly namespace (see "The JavaScript WebAssembly object") |
| 58-webassembly-exceptions | WebAssembly.Tag, WebAssembly.Exception and WebAssembly.JSTag (the same section) |
| 60-messaging | postMessage with the calling window as source (libjavascript notes the caller realm of a cross-realm call), MessageEvent, MessageChannel, MessagePort (over message links when its other side is in another heap), BroadcastChannel across the process |
| 63-websocket, 64-websocket-stream | WebSocket and CloseEvent; WebSocketStream and WebSocketError over it |
| 65-workers | dedicated workers (a realm of the window's runtime) and the runner the shared and service workers' scopes are made with |
| 66-shared-workers | SharedWorker and the shared worker's side in its agent |
| 68-service-workers | navigator.serviceWorker, ServiceWorkerRegistration, ServiceWorker, NavigationPreloadManager |
| 69-service-worker-scope | the service worker's scope in its agent: ExtendableEvent, FetchEvent, ExtendableMessageEvent, Clients, Client, WindowClient |
| 70-geometry | DOMRect, DOMPoint, getBoundingClientRect, getClientRects (an inline element's line fragments, `Web.Layout.BoxGeometry`; moved by position: relative, translation and the scroll containers above), client*, scroll*, offset*, scrolling, scrollIntoView, the window's scroll position, elementFromPoint, scrollingElement, getComputedStyle |
| 71-all-collection | document.all: an HTMLAllCollection (a callable proxy over getElementsByTagName("*"), by index and by name) given [[IsHTMLDDA]] by `natives.markHtmlDda`, so it is typeof "undefined" and false (Polymer resin compares values with it) |
| 71-traversal | NodeFilter, TreeWalker and NodeIterator (createTreeWalker, createNodeIterator) over the bindings' own tree getters, so a polyfill that redefines firstChild does not change what they walk |
| 72-selection | Range.getClientRects and getBoundingClientRect (the layout's line fragments of the text in the range, the boxes of the elements in it: `TScriptLayout.TextRects`); selectionchange, once a task for any number of changes |
| 74-cssom | CSSStyleSheet.replace (replaceSync, then a settled promise) |
| 75-observers | IntersectionObserver and ResizeObserver (checked after observe() and every 200 ms while something is observed) |
| 79-media-elements | HTMLMediaElement per the HTML spec over the native media backend (media.md, "Web media"): the load algorithm (abort, emptied, pending play promises rejected), resource selection (src attribute, `<source>` children with type and media, waiting for a source, a stable state first), networkState and readyState with their events (loadstart, durationchange, resize, loadedmetadata, loadeddata, canplay, canplaythrough, playing, waiting, timeupdate every 250 ms, seeking, seeked, ended, progress, suspend, error), play()/pause() promises, autoplay and play() under the autoplay policy (sound waits for sticky activation when the host blocks audible autoplay; see "User activation"), loop, preload=none deferral, currentTime and fastSeek clamped to seekable, buffered/seekable/played TimeRanges, volume, muted, playbackRate, the poster flag, MediaError, getVideoPlaybackQuality. Without a backend (no libwebmedia) every source fails as unsupported. Natives: `Web.Script.NativeMedia`; the player's notices come through `Web.Media.Elements` (a session per element, its image provider, the element kept alive while playing); `Web.Media.Mutations` watches src changes and inserted sources; `Web.Media.Resources` is the ranged, bounded resource stream |
| 79-media-controls | The native controls of a media element with `controls`: pointer state per element, hover, dragging the seek and volume tracks, clicks (play, mute, fullscreen, the picture), double click to fullscreen, keys when focused (Space/k, arrows, Home/End, m, f), the bar hiding while playing; the painter draws them from `TMediaSession.Controls` (`Web.Media.Controls` geometry, `Web.Paint.MediaControls`), `natives.mediaControlsHit` answers what is under a point |
| 79-media-source | Media Source Extensions (media.md, "Media Source Extensions"): MediaSource, SourceBuffer, SourceBufferList, ManagedMediaSource, ManagedSourceBuffer, BufferedChangeEvent; createObjectURL of a MediaSource; the element's buffered, seekable and duration from the source |
| 79-media-capabilities | navigator.mediaCapabilities (MediaCapabilities: decodingInfo, encodingInfo): configurations checked as the specification asks, answered from the media backend's decoders (canPlayType for files, MediaSource.isTypeSupported for media sources); WebRTC and encoding unsupported; software decoding is smooth up to 1080p60 and never power efficient |
| 79-media-session | the Media Session API: navigator.mediaSession (MediaSession: metadata, playbackState, setActionHandler, setPositionState, setMicrophoneActive, setCameraActive, setScreenshareActive), MediaMetadata, ChapterInformation (see "Media Session") |
| 80-structured-serialize | StructuredSerializeForStorage and StructuredDeserialize to and from bytes (see "IndexedDB, the Cache API and navigator.storage") |
| 81-indexeddb-keys | IndexedDB keys as byte strings that sort as keys, key paths, IDBKeyRange |
| 82-indexeddb-backend | the requests to the storage service and their replies, its notices, tasks that are never clamped |
| 83-indexeddb | IDBFactory (open, deleteDatabase, databases, cmp), IDBDatabase, IDBTransaction, IDBRequest, IDBOpenDBRequest, IDBVersionChangeEvent, DOMStringList |
| 84-indexeddb-stores | IDBObjectStore, IDBIndex, IDBCursor, IDBCursorWithValue |
| 85-storage-manager | StorageManager (navigator.storage: estimate, persist, persisted) |
| 86-cache-storage | CacheStorage (window.caches) and Cache |
| 88-web-locks | Web Locks: navigator.locks (LockManager: request, query) and Lock, over the storage service (web-workers-storage.md, "Web Locks") |
| 87-trusted-types | Trusted Types (see "Trusted Types"): TrustedHTML, TrustedScript, TrustedScriptURL, TrustedTypePolicy, TrustedTypePolicyFactory and window.trustedTypes; the injection sinks wrapped to take trusted values when CSP requires them |
| 98-operation-lengths | generated by `make-operation-lengths.py` from WPT's IDL files (`python3 -I userland/lib/web/make-operation-lengths.py ~/Downloads/sources/wpt/interfaces`): `internal.operationLengths`, the WebIDL length of each operation, constructor and static that has optional arguments or overloads, per interface named in the platform scripts, plus the window's own and mixed-in operations |
| 99-operation-shapes | runs last and shapes every script-made interface member as WebIDL asks (`Web.Script.NativeShapes`: `existingKeys` without materializing lazy members, `makeOperation`, `isScriptFunction`). Operations get the shortest overload's required-argument count as their length, their own name, enumerability, and no prototype or constructor behaviour (generator methods included). Accessors become "get X"/"set X" with lengths 0 and 1. Constants become read-only, enumerable and non-configurable. Interfaces take their constructor length and name. Only script functions are touched; ECMAScript's own built-ins keep their shapes |

The environment hooks they use (`Web.ScriptEnvironment`):
`NavigationTiming`, `StorageArea` and `StorageChanged`,
`MediaEnvironment`, `ScreenWidth`/`ScreenHeight`,
`RequestAnimationFrame`, `SendBeacon`, `StartFetch`/`CancelFetch` with a
`TScriptFetchSink`, and `Layout`, a `TScriptLayout` that answers geometry
and computed values (`Web.Script.Layout` answers from a
`TDocumentLayout` after bringing it up to date; the web view and
webbrowse set one). innerText asks it too (`TScriptLayout.InnerText`:
`Web.Layout.RenderedText` runs HTML's rendered text collection steps
over the boxes, so author CSS's display: none and visibility, a closed
details and white-space count; an element that is not rendered gives
its text content; without a layout the binding falls back to the text
without script, style, noscript and template). The page environment implements them: navigation
timing from `TLoadingContext.Times` (the navigable notes the navigation
start, response start and protocol, the loader DOM interactive, the
DOMContentLoaded and load events; the window's time origin is the
navigation start); local storage per origin from the host's
`TWebStorageRegistry` (a file per origin, saved a second after a change;
the browser keeps it in ~/.settings/browser/storage), session storage
per page; script fetches over the loader's fetch layer
(`Web.Script.PageFetch`: CORS, credentials, cookies, the cache; the
response filtered as the Fetch Standard says: no Set-Cookie, CORS
responses with the safelisted and exposed headers only, opaque ones with
status 0 and no headers); beacons as keepalive no-cors POSTs outside the
document's fetch group; animation frames as the window's frame
callbacks.

**Forms and focus in the DOM.** A form control's state that is not in
its attributes (value and its dirty flag, checkedness, selectedness, the
text selection) lives with the element (`Web.Dom.FormControls`, in the
node's rare data), so the bindings, the web view and the styler see one
value; changing it tells the document's observers
(`ControlStateChanged`: :checked and :placeholder-shown restyle, the
painter shows the value). Inputs and text areas have selectionStart,
selectionEnd, selectionDirection, setSelectionRange and select(). Focus
is the document's (`TDocument.FocusedElement`, `Web.Dom.Focus`: which
elements are focusable areas, and the focusing steps with blur,
focusout, focus and focusin carrying relatedTarget); focus(), blur(),
document.activeElement and the web view all go through it, and the
view follows the document (`FocusChanged`).

**Form pickers and files.** Date, month, week, time and datetime-local
fields drop a picker when pressed (or on F4 and Alt+Down) and still take
typing: a calendar (ISO week numbers for weeks; min and max honoured), a
time picker with OK, or both; colour inputs open the colour dialog and
show a swatch; file inputs open the open dialog (multiple, accept turned
into a filter list) and name the chosen files in their label. The
values are parsed and written by `WebView.PickerValues` (host-tested in
web-ipc-test) and the windows are `WebView.PickerWindows`; the engine
asks its host (`OnFormPicker`, `WebView.Engine.FormPickers.inc`), so a
page in a content process sends `IpcFormPicker` and the browser answers
`IpcFormPickerAnswer` with the files' contents (a content process cannot
open files; at most 64 MiB). Files dropped on the view go to the file
input under the pointer (`IpcDropFiles`). A file input keeps its files as
form state (`InputFiles`, `SetInputFiles`): `input.files` is a FileList
of File objects (`platform/73-input-files.js`), FormData carries them,
and a submission (from the user or `form.submit()`) hands each chosen
file with its contents to the one form encoder, `Web.Forms.Submission`,
which writes it into a multipart/form-data body in the form's encoding. A focused field draws its
selection, and the pointer places the caret, drags a selection, selects
a word with a double press and all with a triple one
(`WebView.Engine.FieldPointer.inc`). The thin bars of inner scroll
containers drag and page on a track press (`WebView.Engine.InnerBars.inc`).
Text in a frame's document (one in the same process) is selected apart
from the page's: a press in the frame starts a selection over the
frame's layout and painter, found by its document each time, so a frame
that navigates or goes away ends it; copying takes it, and it is drawn
clipped to the frame (`WebView.Engine.FrameSelection.inc`).

**The details element.** A summary's activation behavior (the user's
click in the web view, a script's click()) only toggles the details'
open attribute. The attribute changed steps (`TScriptDocumentObserver.
AttributeChanged`) hand each change of the attribute's presence to
`platform/79-details.js`, which queues a task firing a ToggleEvent
(oldState, newState); a change while one is queued cancels it and the
new one keeps its old state, so opening and closing in one task fires
one toggle ("closed" to "closed"), as HTML's details toggle task
tracker says. The name attribute's exclusive groups are not done.

The user agent is `Mozilla/5.0 (X11; FreePascalOS x86_64)
AppleWebKit/537.36 (KHTML, like Gecko) libweb/1.0 Safari/537.36`
(aarch64 on ARM; `WebView.Network`, the script environment's default
the same): it names the platform and the engine, and carries the
compatibility tokens every engine sends, without which sites send
reduced pages (Google answers a bare "libweb" with its basic page and
"Update your browser" for search).

**Google search.** The home page loads without script errors; typing
in the search box (Google's textarea, focused by its script) and Enter
go through its keydown handler and form submission; the results URL
answers with the "SearchGuard" challenge, whose BotGuard program runs
(it needs an about:blank iframe's realm for pristine built-ins). With
the same clock, random numbers and cookies the challenge's token is byte
for byte the token Firefox computes (checked on the host with an
instrumented copy of the page, the engine and Firefox side by side);
Google then redirects this engine to its CAPTCHA page ("unusual
traffic", /sorry/index), whose reCAPTCHA widget needs src iframes.

Events the engine fires are released, never freed (a listener that
touches one makes a wrapper holding a reference: the collector read
freed events, the DuckDuckGo crash), keep isTrusted (only script's
dispatchEvent clears it; the platform scripts fire theirs through
`internal.fire`, the dispatchTrusted native, so a message from
postMessage, a port, a socket or a worker is trusted as in other
engines: Cloudflare Turnstile ignores untrusted messages), and hold only node targets: the window,
XMLHttpRequest, AbortSignal and other targets belong to their wrappers,
which the event's wrapper keeps alive (an event freed after its target
called it back). Promises rejected with no handler are reported to the
console ("Uncaught (in promise) ...") after a microtask checkpoint.
DOMParser parses text/html without scripting (the XML types give a
parsererror document); elements in the SVG namespace are SVGElement,
SVGGraphicsElement or SVGSVGElement with style, dataset, tabIndex,
focus and blur (the HTMLOrSVGElement and ElementCSSInlineStyle mixins).
Location's setters (href, protocol, host, hostname, port, pathname,
search, hash) navigate, so window.location = url works. HTML's cloning
steps: a cloned script that already ran does not run again, cloned
inputs and textareas keep their value and checkedness.

**Ranges and the selection** (`Web.Dom.Ranges.inc`, `Web.Dom.Selection.inc`,
`Web.Dom.RangeContents`, `Web.Bindings.Ranges`). A `TLiveRange` is two
boundary points kept valid by the mutation algorithms: the document
lists its live ranges and insert, remove, replace data (and setting the
data), splitText and normalize adjust them as the DOM Standard says (a
document with no ranges pays one comparison). Ranges are reference
counted; they hold references to their boundary nodes, except the
document's selection range, which is always in its document (the
document must not keep itself alive through it; when the document goes
the range lets go of its nodes). Range has the boundary setters and
checks (IndexSizeError, InvalidNodeTypeError), collapse, selectNode(Contents),
compareBoundaryPoints, comparePoint, isPointInRange, intersectsNode,
cloneContents, extractContents, deleteContents, insertNode,
surroundContents, cloneRange, createContextualFragment and its text;
StaticRange its points. A range has one wrapper (the selection's range
read twice is the same object). The document's `TDocumentSelection` is
one range or none and a direction: getSelection (window and document)
gives the window's one Selection with anchor and focus, type,
direction, getRangeAt, addRange (the range itself becomes the
selection's), removeRange, removeAllRanges, collapse, setPosition,
collapseToStart/End, extend, setBaseAndExtent, selectAllChildren,
containsNode, deleteFromDocument and toString (modify does nothing yet).
Every change tells the document's observers (`SelectionChanged`): the
script context queues selectionchange, the web view repaints. The web
view's text selection is the document's: the user's selection becomes
a DOM range and a range script makes is painted (`WebView.SelectionMapping`
maps a place in the painted text to a node and offset and back;
`Web.Layout.TextOffsets` walks a text node's data against its box's
rendered text across collapsed white space).

**The CSSOM** (`Web.Bindings.StyleSheets`, `Web.Style.DocumentSheets`).
Script and styling share the sheet objects: a document's
`TDocumentSheets` (made on demand, freed with the document) parses each
`<style>`'s sheet when first asked for (script right after inserting
the element, or the styler) and again when its text or media changes,
mirrors the `<link>` sheets the resources own, and keeps the sheets
script makes and the adopted ones (which come after the document's).
document.styleSheets reads the document's style and link elements in
tree order from a list kept until the tree changes (`TreeOrderSheets`),
not from a walk of the document per length or item read: an obfuscated
script on an online shop's pages reads every rule of every sheet
(styleSheets[i].cssRules[j].cssText) ten thousand times a second, and
those walks were 17% of its page's time. For the same script a style
rule without child rules keeps its cssText until its declarations
change (a declaration block counts its changes, `Version`) or
selectorText replaces its selectors (`TCssStyleRule.CssText`), and a
selector list, which does not change once parsed, keeps its text:
serializing was 6% of the page thread's samples, now under 1%.
document.styleSheets, a style or link element's sheet, CSSStyleSheet
(cssRules, insertRule, deleteRule, the legacy rules, addRule and
removeRule, replaceSync, replace, the constructor with baseURL, media
and disabled), adoptedStyleSheets (a plain array: assigning it takes
effect, changing it in place does not), StyleSheet's ownerNode, href,
title, media and disabled, MediaList, CSSRuleList, and CSSRule with
cssText, parentRule, parentStyleSheet and type; CSSStyleRule
(selectorText, style), CSSGroupingRule (cssRules, insertRule,
deleteRule), CSSMediaRule, CSSSupportsRule, CSSLayerBlockRule,
CSSImportRule, CSSNamespaceRule, CSSFontFaceRule, CSSKeyframesRule
(name, cssRules, appendRule, deleteRule, findRule) and CSSKeyframeRule
(keyText, style). A sheet's or rule's one wrapper is in its HostData;
libcss tells the wrapper when the object is freed (`CssHostDataFreed`).
Changes go to the document's sheets: a rule inserted at the end of a
sheet (what emotion and styled-components do, rule after rule) is
indexed at once when that sheet is the last in effect
(`TCssStyleEngine.AppendRule` adds its selectors after every other
entry), anything else has the sheets indexed again before the next
style; either way the document is restyled. A rule's style changes its
declaration block in place (the index points at it). Removed rules,
replaced selectors and sheets of removed or reparsed `<style>` elements
are retired and freed once the engine has indexed again.

**Not done yet**:
TreeWalker, `<object>` and `<embed>` documents, frameset
layout (`<frame>` loads but is laid out as an inline replaced box),
module shared and service workers, Web Animations (CSS animations and transitions run, see
Styling), Selection.modify, @import in insertRule loading its sheet,
ObservableArray for adoptedStyleSheets, the storage event between
windows.
**Shadow DOM** (`bindings/Shadow.webidl`, `Web.Bindings.Shadow`):
ShadowRoot (mode, delegatesFocus, slotAssignment, clonable,
serializable, host, onslotchange, activeElement retargeted,
adoptedStyleSheets, innerHTML, getHTML, setHTMLUnsafe), attachShadow,
shadowRoot (null for closed roots), Element.part, setHTMLUnsafe, the
Slottable mixin (assignedSlot, null into closed trees), the slot's
assignedNodes and assignedElements ({flatten}) and assign;
getRootNode({composed}), document.activeElement retargeted to the host.

**Custom elements** (`bindings/CustomElements.webidl`,
`Web.Bindings.CustomElementRegistry`, `Web.Bindings.CustomElements`,
the DOM's part in `Web.Dom.CustomElements.inc`). Each window has a
CustomElementRegistry (define with its checks, the lifecycle callbacks,
observedAttributes, disabledFeatures and formAssociated read once; get,
getName, whenDefined's promise, upgrade). Every HTML element
interface's constructor is [HTMLConstructor] (make-bindings.py points
them at one routine): new on a defined class makes an element of its
definition, and inside an upgrade it takes the element being upgraded
off the definition's construction stack. The DOM keeps each element's
custom element state (undefined for valid custom names until defined,
:defined), is value and definition (reference counted: the registry,
each element and each pending upgrade hold one), and calls the
registry - its CustomElementHost - only for elements flagged as
candidates: connected (connectedCallback or an upgrade attempt),
disconnected, adopted, attribute changes of custom elements. Reactions
go to the element's reaction queue and the current element queue of
the reactions stack, which the dispatcher pushes around every operation
and attribute setter ([CEReactions]; a pending script exception waits
while they run) - and around a CSS property assignment of an inline
style and the named setters and deleters (dataset), which change
attributes without being a binding's method - or the backup element
queue (a microtask). (Leaving a style change's attributeChangedCallback
to a microtask let two of them pile up, which Polymer's attribute to
property sync then turned into an endless recursion on YouTube.)
createElement and createElementNS take the is option and construct
defined elements at once; clones and innerHTML make undefined elements
that upgrade when connected (the fragment parser's document has no
registry); is values are serialized. Customized built-ins (extends)
work through createElement, new and markup. attachInternals gives
ElementInternals: form-associated custom elements are listed in their
form (elements, length, validity, submission with the value
setFormValue gave: a string under the element's name or a FormData's
entries), setValidity with the flags and message, validity
(ValidityState), validationMessage, willValidate, checkValidity and
reportValidity (invalid events), labels, form, the formAssociated,
formReset and formDisabled callbacks, shadowRoot (when available to the
internals), states (CustomStateSet, :state() through the style
adapter), role and a few ARIA values kept.

**Web Animations** (`platform/77-animations.js`,
`Web.Script.NativeAnimations`, `Web.Style.ScriptAnimations`).
document.timeline (DocumentTimeline over performance.now),
KeyframeEffect (keyframes in the array and the property-indexed forms,
offsets checked and computed, easing and composite per keyframe,
getKeyframes, setKeyframes, target, the copy constructor),
AnimationEffect's timing (getTiming, getComputedTiming with the phases,
fill modes, iteration start, directions and the effect's easing through
libcss, updateTiming with its checks), Animation (play with auto-rewind
and the pending play task finished at the next frame, pause, finish,
cancel, reverse, playbackRate and updatePlaybackRate, the currentTime
and startTime setters, playState, pending, the ready and finished
promises, finish, cancel and remove events as AnimationPlaybackEvent,
persist, commitStyles), Element.animate, Element.getAnimations
({subtree}), Document.getAnimations and ShadowRoot.getAnimations. Each
frame the script works out every effect's progress and hands it to
styling with the effect's keyframes; `TStyleAnimations.Animate` applies
the effects in effect order over the CSS animations and under the
transitions, interpolating each property between the keyframes around
the progress (an implicit 0% or 100% keyframe is the underlying value).
The CSS animations and transitions the styler runs appear as
CSSAnimation and CSSTransition objects (animationName,
transitionProperty, playState, currentTime, startTime, the effect's
timing; pause, play, cancel, finish and seeking reach the styler
through `TScriptLayout`). Not yet: composite add and accumulate
(applied as replace), the automatic removal of replaced animations.

**Fullscreen and Pointer Lock** (`platform/78-screen-modes.js`,
`Web.Script.NativeScreenModes`). requestFullscreen (connected HTML, SVG
or MathML elements, not dialogs, in the window's document; in a frame
only with allowfullscreen), exitFullscreen, fullscreenElement
(retargeted; ShadowRoot's too), fullscreenEnabled, fullscreen, the
fullscreenchange and fullscreenerror events at the next frame and the
promises; the document's fullscreen element (`TDocument.FullscreenElement`)
matches :fullscreen and the engine's user agent sheet makes it fill the
viewport above everything. requestPointerLock (a promise),
exitPointerLock, pointerLockElement, pointerlockchange and
pointerlockerror, MouseEvent's movementX and movementY (also in the
dictionary). Both ask the host through the script environment
(`RequestFullscreen`, `RequestPointerLock`: granted, denied, or
unsupported); requestFullscreen first needs transient user activation
and consumes it, requestPointerLock needs it unless the page itself
released its last lock; removing the element, or the host
leaving the mode by itself (the platform callbacks onFullscreenEnded and
onPointerLockEnded) ends it. A sandboxed frame locks the pointer only
with allow-pointer-lock. The web view asks the browser (which then
fills the screen with the page alone) and locks the pointer through the
display server (see the web view and the display server's pointer
lock); Escape leaves the lock, else fullscreen.

**User activation** (HTML "User activation"; `Web.UserActivation`,
`Web.Script.UserActivation`, `platform/31-user-activation.js`). Each
window (`TBindingContext.UserActivation`) keeps the time of its last
activation and of its last history-action activation: it has sticky
activation once activated, transient activation for 5 seconds after
(`TransientActivationMilliseconds`), unless consumed. A trusted event
whose `TEvent.TriggersUserActivation` says so - keydown but not
Escape, mousedown, pointerdown of a mouse, pointerup of other pointers,
touchend - tells its document's observers (`TDocument.
NotifyUserActivation`) before it is dispatched; the window's observer
activates the window, its ancestors' windows and its descendants of
the same origin. Consuming (window.open, a form opening a new window,
requestFullscreen) clears the transient activation of every window of
the top-level window's tree. The pop-up blocking of the web view
judges `OpenWindow`'s UserActivated; media with sound plays without
sticky activation only when the environment's `AudibleAutoplayAllowed`
says so (`TPageScriptExecutor.AudibleAutoplayBlocked`, off by
default); play() then rejects with NotAllowedError.

**Rejected promises** (HTML 8.1.4.7): a promise left rejected at a
checkpoint gets a task (`natives.onUnhandledRejection`) that fires
unhandledrejection unless the promise got a handler meanwhile
(`natives.promiseIsHandled`); one still unhandled after its event joins
the outstanding set. libjavascript lists a rejected promise whose first
handler comes after it left the unhandled list
(`TJsEngine.TakeLateHandledRejections`); the checkpoint hands those to
`natives.onRejectionHandled`, which fires rejectionhandled in a task for
the outstanding ones.

**Environment tasks** (`internal.queueEnvironmentTask` in
`platform/00-base.js`): a platform script queues a task on the window's
event loop through `natives.queueTask` (the DOM manipulation task
source); `natives.onQueuedTask(id)` runs it. IndexedDB, the scheduler and
the cookie store use it; without the native (a worker) it falls back to
a zero timer.

**Task scheduling** (Prioritized Task Scheduling; `platform/51-scheduling.js`).
`scheduler.postTask` and `scheduler.yield` keep six queues, a
continuation queue and a task queue for each priority (user-blocking,
user-visible, background), continuations first; every task queued
asks for one environment task, which runs the first runnable task of
the highest queue, so scheduler tasks take turns with the event loop's
other tasks. A delay waits on a timer before queueing. A TaskSignal's
priority change moves its queued tasks (in their order, by sequence
number) and fires prioritychange; an abort rejects the task's promise,
even when its callback is running. AbortSignal.any and TaskSignal.any
make dependent signals over flattened sources (DOM's "create a
dependent abort signal", `internal.followSignals`), aborted before the
abort steps of any of them run. `scheduler.yield()` inherits the
priority and signal of the task it runs in: the state is the realm's
continuation data (libjavascript, javascript-wasm.md), which every
promise job and queueMicrotask callback carry from the code that made
them, so it survives await (`natives.continuationData`,
`setContinuationData` in `Web.Script.NativeDevice`).

**Trusted Types** (`platform/87-trusted-types.js`,
`Web.Fetch.CspTrustedTypes`, `Web.Script.NativeTrustedTypes`). Policies
come from `trustedTypes.createPolicy`, limited by CSP's `trusted-types`
directive (names, 'none', 'allow-duplicates', *; a refusal is reported
as 'trusted-types-policy'). When a policy has `require-trusted-types-for
'script'`, the sinks take Trusted values: a string goes through the
default policy, and if that gives nothing the sink reports
'require-trusted-types-for' (sample "Sink|text") and, enforced, throws
a TypeError. The sinks are wrapped in script: innerHTML, outerHTML,
insertAdjacentHTML, setHTMLUnsafe (elements and shadow roots),
createContextualFragment, DOMParser.parseFromString,
Document.parseHTMLUnsafe, iframe srcdoc, a script's src, text,
textContent and innerText (on HTMLScriptElement.prototype only),
document.write and writeln, string timers, Worker and SharedWorker
URLs, and attributes by their type (event handlers, script URLs:
setAttribute, setAttributeNS, Attr.value). eval and Function go through
libjavascript's hooks: `HostGetCodeForEval` (`TJsRealm.CodeForEval`,
answered by `natives.onCodeForEval`) makes a TrustedScript count as
its code, and `HostEnsureCanCompileStrings`
(`TBindingContext.CompileStringsAllowed`) is told the kind (eval or
Function) and whether the code came from such objects; untrusted code
goes through the default policy (`natives.onCompileStrings`) and is
refused unless the policy returns it unchanged, then CSP's
'unsafe-eval' check runs.

**Web Cryptography** (`platform/36-` and `42-` to `45-`,
`Web.Script.NativeCryptoCiphers`, `Web.Script.NativeCryptoKeys`). The
scripts do what the standard's methods say (argument conversion,
normalizing the algorithm into its operation's dictionary in WebIDL's
member order, the key's algorithm and usages, the operation, a
rejected promise for every failure) and the natives do the
cryptography over libcryptography, on bytes: AES (any GCM nonce
length, tags of 32 to 128 bits; CTR with a counter of 1 to 128 bits),
HMAC, HKDF, PBKDF2, ECDSA and ECDH on P-256, P-384 and P-521, Ed25519,
X25519, and RSA (`Crypto.RsaPrivate`: PKCS #1 v1.5 and PSS signing,
OAEP; `Crypto.RsaKeyGeneration`: new keys of 256 to 8192 bits, public
exponent 3 or 65537). A key's material stays in the script heap with
the CryptoKey (a WeakMap); formats raw (raw-public, raw-secret), spki,
pkcs8 and jwk. wrapKey and unwrapKey use AES-KW or any cipher's
encrypt/decrypt, a JWK as its JSON text. Not there: Ed448, X448,
ML-KEM and ML-DSA (the "modern algorithms" draft), CryptoKey in
structured clone, compressed elliptic curve points.

**Media Session** (`platform/79-media-session.js`,
`Web.Script.NativeMediaSession`). Each change of the session (metadata,
playback state, the actions with a handler, the position state) goes
to `TScriptEnvironment.MediaSessionChanged` as lines; only the
top-level window's reaches the host (`TPageScriptExecutor.
OnMediaSessionChanged`, then `TWebEngineView.OnMediaSession`, and from
a content process IpcMediaSessionState 236). The browser shows the
active tab's session, or else a tab whose session plays, as previous,
play or pause and next buttons on its taskbar button's thumbnail (as
the Media Player does); a press goes back as an action
(`TWebView.MediaSessionAction`, IpcMediaSessionAction 154, then
`TPageScriptExecutor.MediaSessionAction`: `natives.onMediaSessionAction`
runs the page's handler). A new document starts without a session.
There is no tab audio indicator or media key handling yet for it to
use; artwork is resolved but not fetched.

**Not done yet**: TreeWalker, `<object>` and `<embed>`
documents, frameset layout (`<frame>` loads but is laid out as an
inline replaced box), shared and service workers, Selection.modify, @import in insertRule loading its
sheet, ObservableArray for adoptedStyleSheets, the storage event
between windows, a shadow root's delegatesFocus in the focusing steps,
@keyframes and @font-face in shadow tree sheets.

**Added for html5test.co** (docs/html5test-gaps.md has the results and
what is left):

- Images: an img loads also outside the document; its image request
  (`Web.Dom.ImageRequests`, owned by the element, filled by the image
  loader) gives naturalWidth, naturalHeight, complete and currentSrc;
  width and height are the rendered content box, else the attribute,
  else the natural size. getComputedStyle's width and height are the
  resolved values (the used size of a rendered box by its box-sizing).
- Forms: `Web.Dom.InputValues` has the number, range, date and time
  microsyntaxes, each type's value as a number and back and the value
  sanitization algorithms (sanitized also when read, so a changed type,
  min, max or step applies at once); valueAsNumber for all of them,
  valueAsDate (`platform/73-input-dates.js`), stepUp and stepDown. The
  user's text in a number, date or time field is kept as its edit text
  (`TFormControlState.EditText`), shown and edited while the value is
  what it sanitizes to. fieldset.elements.
- EventSource (`platform/62-eventsource.js`) over the platform fetch:
  the stream parsed as it arrives, reconnection with Last-Event-ID.
- WheelEvent (`Web.Bindings.WheelEvents`, `bindings/WheelEvents.webidl`):
  constructed by pages with their deltas.
- PointerEvent and pointer capture (`Web.Dom.PointerCapture`: the
  pending capture kept by the document and dropped when the element
  leaves it); the pointer events themselves come from the web view
  (WebView.MouseEvents).
- DataTransfer's string data, its files (a drop's, `files` as a
  FileList through `natives.dataTransferFiles`), ClipboardEvent and
  DragEvent (`Web.Dom.DataTransfer`); protected mode (a dragover's)
  lists the types without the data. The events come from the web view
  (WebView.ClipboardEvents, WebView.DragEvents; CompositionEvent from
  WebView.Composition).
- Access keys (`Web.Dom.AccessKeys`): the assigned key and
  accessKeyLabel ("Alt+Shift+K", the keys the web view takes).
- The preload cache remembers what loaders asked for, so the scanner
  does not fetch again what the parser has already requested.
