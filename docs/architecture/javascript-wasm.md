# JavaScript and WebAssembly engines

<!-- summary: libjavascript, the WebAssembly engine, test262 -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## JavaScript engine

libjavascript (`userland/lib/javascript`, units `Js.*`, built as
`libjavascript.so` for amd64 and arm64 on libsystem alone) is an
ECMAScript engine made for speed and a small footprint, with an
embedding API for libweb's DOM bindings. `js` (`userland/commands/js/js.pas`,
units in `userland/commands/js`) runs a file, `-e` code or a REPL.

**Values** (`Js.Values`) are 64-bit NaN-boxed words: every double but
NaN is its own bit pattern, the negative quiet NaN space above the one
canonical NaN carries tagged values (top 16 bits: FFF9 int32, FFFA
undefined/null/false/true/the hole/the exception mark, FFFB object,
FFFC string, FFFD symbol, FFFE BigInt; pointers in the low 48 bits).
Numbers, booleans, null and undefined never allocate; integral doubles
in the int32 range are kept as integers so loops and indexing take
integer paths. A routine that has thrown returns `JsException`; the
thrown value waits in the runtime (no Pascal exception per JS throw).

**Pascal exceptions under a script** (a built-in's range check, a host
callback's fault) are caught where the interpreter loop is entered
(`TJsInterpreterRealm.Run` around `RunLoop`): the run depth and the
temporary roots go back to their entry values and the exception is
thrown to the script at the instruction the topmost frame stands on, so
its catch and finally blocks see it. An `EJsError` (a host call that let
a script's exception out) throws the original value again, keeping a
termination uncatchable; an `EOutOfMemory` goes on to the embedder;
anything else is an InternalError naming the Pascal class, and
`Js.Runtime.PascalExceptionReporter` is told first (webcontent prints the
back trace for scripts/symbolize.py). The guard costs one exception
frame per entry into the loop (about 5 ns per call from Pascal).

**Strings** (`Js.Strings`) are immutable UTF-16 sequences stored with one
byte per unit when Latin-1 and two otherwise; concatenations longer than
40 units make ropes, flattened (iteratively, never recursively) on first
read. Property keys are atoms (`Js.Atoms`: interned strings, compared by
pointer; the table is weak) or symbols, or int32 values for array indices
below 2^31 (2^31 - 1 included); the indices from 2^31 to 2^32 - 2 are
atoms, which arrays still treat as indices (`KeyArrayIndex`: they extend
and truncate the length, and own keys order them after the int32 ones,
by value). Case mapping (`Js.CaseMapping`: toLowerCase, toUpperCase,
localeCompare's folding) uses the full Unicode mappings
(SpecialCasing's unconditional ones included, from
`Js.UnicodeTextData`) and Final_Sigma (Cased and Case_Ignorable around
a capital sigma); it maps runs of well-formed text and leaves lone
surrogates as they are.

**Objects** (`Js.Objects`, `Js.Shapes`) have a shape (hidden class: a
parent plus one property, with transitions to children that are weak and
die with their last object), four inline slots and a slot buffer, a
prototype, and dense elements in an array of their own (holes marked;
sealed and frozen elements by a flag, not by moving them). Many
properties, a delete or a reconfiguration turn an object's shape into a
dictionary of its own that it changes in place, bumping a generation
number. The internal methods are virtual: arrays (length), String
objects, arguments, proxies and host objects override them; the fast
paths read shapes and elements directly.

**Compiler.** `Js.Lexer` → `Js.Parser` (recursive descent, precedence
climbing, cover grammars for arrows and destructuring; scopes and
references recorded while parsing; nesting bounded) → `Js.Scopes`
(resolves each identifier to its variable; a variable used by a nested
function is captured; this/new.target/super/arguments used from arrows
become captured implicit variables of the enclosing function) → the
compiler in four layers (`Js.CodeBuilder`, `Js.ExpressionCompiler`,
`Js.StatementCompiler`, `Js.Compiler`) emitting register bytecode
(`Js.Bytecode`). Locals live in registers, captured variables in
per-scope environments (a scope only gets one when something in it is
captured; a for-let loop copies its environment per iteration).
finally blocks are copied in front of each jump out of them and compiled
once more as an exception handler; their copies are gaps in the
protected ranges. The temporal dead zone is checked only where a read
can precede initialisation. A script's own declarations are global
bindings found by name (var/function on the global object, let/const/
class in the global lexical environment).

**Language semantics, as test262 checks them.**
- *Declarations.* Annex B.3.2-3.5 block functions are a var of their
  function only when that var would not clash, decided at the end of
  the var scope (`DeclareBlockFunctionVars`). GlobalDeclarationInstantiation
  checks every name before binding any (`opCheckGlobalDeclaration`),
  and indirect eval does the same. Parameters have a dead zone.
- *Var scopes.* When the parameters have expressions, the body gets a
  var scope of its own (`TJsScope.IsFunctionBody`,
  `TJsFunctionInfo.BodyScope`, chain flag bit 16 in `Js.EvalScopes`);
  same-named parameters' values are copied into it. A class static block
  is a var scope too. A direct eval's var may not repeat a parameter
  name, and `eval(...args)` is still a direct eval (opDirectEval with
  count -1-array).
- *Cover grammar.* Shorthand `a = 1` initializers and duplicate
  `__proto__` are recorded (`FCoverError`) and deferred
  (`FDeferCoverError`) only while the literal may still become a
  pattern; a member access or parentheses around it makes them errors.
  Parenthesized literals and assignments are no nested targets. An
  arrow head records the last `await`/`yield` (`FLastAwait`,
  `FLastAwaitExpression`, `FLastYield`); the parameters are checked
  against them, and an arrow body's own do not count.
- *References are resolved once.* An identifier that is read and
  written (assignment, update) is resolved before the right-hand side,
  through with objects and eval vars: `opResolveDynamic` leaves the
  object that has the name, then `opGetBindingValue`/`opSetBindingValue`
  use it. A with object's binding is checked again when its value is
  read. A super reference checks this, evaluates its key, then takes
  its base (`opGetSuperBase`); `opGetSuper`/`opSetSuper` take that base
  and convert the key once. `super()` takes the super constructor before
  its arguments. A nullish base fails before its key is converted.
- *Destructuring* evaluates each member target before taking its value
  (`TJsElementFetch`, `BindElement`); `opIteratorCloseQuiet` has the
  completion as a second operand and closes non-quietly on a generator
  return.
- *Completion values.* if, loops, switch, try and with start from
  undefined, and so does a catch block. A finally block that ends
  normally leaves the try statement's value.
- *Async generators.* `yield*` runs a state machine (`StepAsyncDelegate`)
  that awaits each step. Sync iterators are wrapped in a real
  %AsyncFromSyncIteratorPrototype% (`Js.Builtins.AsyncFromSync`). A
  return is awaited, and so are the return value and yield.
- *Private elements* are added to the object itself, whatever it is
  (`AddPrivateElement`: a proxy's traps are not asked). Private methods
  are not writable (`opDefinePrivateMethod`), and initialising a private
  accessor twice fails. Base class fields are defined before the
  parameters are bound.
- *Realms.* A generator object reads its function's prototype after the
  parameters are bound. The defaults, and a closure's prototype object,
  come from the function's realm (`FunctionRealm`).
- *Module code.* `await` is reserved at any depth, there are no
  HTML-like comments, and top-level functions are lexical. An import
  attribute the engine does not support (a key other than type, a type
  other than json) is recorded by the parser (`Unsupported` in the
  request) and fails the module's loading with a SyntaxError, not its
  parse. A rejected async module settles its own promise before its
  parents'.
- *Identifiers* are ID_Start / ID_Continue (with ZWNJ and ZWJ) from the
  Unicode tables (`Js.UnicodeProperties`), escapes and supplementary
  code points included.
- *Proper tail calls.* A call in tail position of strict code (a
  return, an arrow's expression body, through ?:, &&, || and ,) outside
  try, finally, for-of and using is `opTailCall` (`opTailDirectEval`
  for a direct eval's shape); `ReplaceFrameWithCall` moves the callee,
  this and the arguments down over the caller's frame and enters the
  callee in its place. Calls it cannot replace (generators, async
  functions, class constructors, foreign realms, native functions) are
  ordinary calls.
- *Class code is strict* in sloppy code too: its heritage and computed
  keys set and delete with the strict opcodes (`opSetNamedStrict`,
  `opSetIndexStrict`, `opDeleteNamedStrict`, `opDeleteIndexStrict`,
  chosen by `StrictOpcode`), and an assignment to an undeclared name
  throws.
- *Derived constructors.* The checks after the body ([[Construct]]'s:
  this never initialised, a return value that is not an object or
  undefined) are made at the return (`DoReturn`), in the caller's realm
  when the constructor was entered from another (`ConstructErrorRealm`).
- *Parameter patterns* bind element by element: a later element's
  default reads an earlier binding (`MarkParametersInitialized` puts
  each element's dead zone end after it).
- *Object.prototype* is an immutable prototype exotic object
  (`ObjectImmutablePrototype`). JSON.parse gives a reviver the source
  text of each primitive (`context.source`, from parse records), and
  %ThrowTypeError% is frozen.
- *Sloppy functions* get own `caller` (undefined) and `arguments` (null)
  properties. They are made with the prototype (`IsLazyMemberKey`), so
  the legacy reads never throw.
- *The Function constructor* checks that its parameters and body each
  end where they were put (`BodyOpen`/`BodyClose`). Its function is
  named anonymous without binding that name.

**Lexer and syntax tree.** A token is a record without strings (kind,
offsets, line, column, number, an index into the lexer's name table):
the parser copies tokens freely. Identifier names and reserved words
are interned once per source, and a name's entry says whether it is a
reserved word or a contextual word (async, await, yield, let, of...),
so keywords are never looked up by text. String, template, regular
expression and BigInt values are taken from the source only when the
parser asks for them. Nodes live in pooled memory (`Js.NodePool`:
zeroed slots handed out in order from blocks, the latest given back
together) instead of one heap object each.

**Lazy compilation.** A function of 64 source characters or more
(160 before: the shop page's compiled code went from 35.7 to 30.6 MB of
script heap; not class constructors, field initializers, functions using private
names, or a function or arrow right inside parentheses - an IIFE,
called at once, which would otherwise be parsed twice: a bundle's
whole body) gets a stub TJsCode: its flags, name, length and source
range, and a TJsLazyFunction holding the position of its parameter list
and the chain of scopes around it (`Js.EvalScopes`). The first parse
still checks its early errors (by the same code as a full parse) and
marks the outer variables it uses as captured; then its syntax tree is
released (`Js.LazyBodies`): all the scope analysis still needs of it is
its scopes and their references, one identifier per name and scope,
copied into nodes of their own, and every node made since the function
began goes back to the pool for the next function. A lazy body costs a
scratch tree, reset when it is checked (an 11 MB bundle keeps 800 000
nodes of eager code; it parsed at 15 million characters a second, 38
now). Its bytecode is made on the first call (EnterFrame), by
parsing the function again from its parameters inside scopes rebuilt
from the chain, so its identifiers resolve to the same environment hops
and slots. The closures keep the TJsCode, which is filled in place.
Only the function's own text is lexed then: the parser and lexer take
a window of the source (`TJsParser.CreateWindow`), with positions still
those of the whole source.

**Scripts parsed off the page thread** (`Js.PreparedScripts`): the
parser and the tree are independent of a realm, so an embedder can make
a `TJsPreparedScript` from a script's text and call `Parse` (decode,
parse, resolve scopes) on any thread; `TJsEngine.EvaluatePrepared`
then only compiles the tree (`CompileResolvedProgram`) and runs it. A
script that does not parse keeps no tree and is compiled again from its
text when it runs, so the error is reported as usual. libweb parses
external classic scripts of 48 KiB or more this way
(`Web.Script.Preparations`, below in the web engine notes): on YouTube's
watch page playback started about 1.4 s earlier and the first paint
0.3 s earlier.

**Code cache** (`Js.CodeSerialization`): a script's compiled code is
written out and made again in another realm, page or run, as Firefox
keeps a script's bytecode with its cache entry. The bytes hold the
TJsCode tree as it is when written: the top level, every function
compiled so far and the stubs of those still lazy (TJsLazyFunction:
source position, flags, name, and the chain of scopes it compiles
against, TJsEvalChain cells shared as in memory), so lazy compilation
goes on from them. Strings are written once (atoms are interned again),
constants are numbers, strings, BigInts (as text) and tagged templates'
strings arrays (made again in the realm, `NewTemplateObject`); a module's
code or shared built-ins are not written. The source text is not in
the bytes: the caller has the same text (it found the bytes by the
text's digest) and the code is made for it. The bytes start with an
identity: the format, the opcode count and the build time of every unit
that shapes code (`NoteCodeShapingUnit` in their initialization:
lexer, parser, scopes, compilers, interpreter, TJsCode), so bytes of
another build are refused. The reader checks every count and index
against the bytes it has and returns nil instead of failing; the bytes'
checksum is the store's (`Web.Script.CodeCache`). In the engine,
`TJsPreparedScript.CachedCode` is used instead of parsing, `KeepCode`
keeps the code the script ran as (a root of the engine) and
`SerializeKeptScript` writes it out later with the functions compiled
meanwhile. `make javascript-test` runs every script test a second time
from its cached code, and checks cut and foreign bytes are refused.

**Script sources** (`TJsSource`) keep text that is mostly Latin-1 in
one byte per unit, the few units beyond Latin-1 apart by position
(`PlaceholderUnit` in their place, found by binary search); text with
more of them than a sixth of its length, and the shared built-ins'
text, stays UTF-16. Slice, UnitAt and Length read it (toString, lazy
compilation, the callee text of a not-a-function error). The shop
page's sources went from 38.2 to 19.5 MB of script heap. A function's
property caches are made when it first runs (`TJsCode.CacheCount`,
made as the interpreter loads its frame): half of that page's cache
memory belonged to functions compiled and never called (TJsCode 39.6
to 35.1 MB).

A chain is a TJsEvalChain cell per scope linked outward, made once per
scope (`TJsScope.Snapshot`) and shared: by the functions of one scope,
and by the functions compiled later inside a function rebuilt from it.
A rebuilt scope does not declare its variables up front: they come from
the cell's name index when looked up (`TJsScopeBacking`), so compiling
a small function inside a bundle's top level scope of thousands of
names costs a few lookups, not thousands of declarations (and the chains
are not thousands of copies of that scope: 255 MB of a page's script
heap before). Scopes with more than 12 variables find names through a
hash (`TJsScope.Find`); the lexer keeps each identifier name once per
source.

**Direct eval, with, arguments** (`Js.Scopes`, `Js.EvalScopes`,
`Js.DirectEval`, `Js.Arguments`). A call `eval(...)` marks every scope
around it exposed: their variables live in environments, and the
function keeps its this, new.target, home object and arguments as
implicit variables. The call site keeps a TJsEvalChain (each scope's
kind, environment size and variables with their slots); at run time,
when the callee is %eval%, the source is parsed inside scopes rebuilt
from it and compiled like an arrow's body, then run as a closure on the
caller's environment at the call - no lookup by name. Sloppy var and
function declarations go to an existing binding of the function, to
the global object at a script's top level, or to the function's eval
var object, which the names of the function and of everything nested
in it look in before the scopes outside. A with statement keeps its
object (ToObject) in a scope's environment; every identifier inside it
records the with objects (and eval var objects) on its way out and
compiles to lookups in them first (opLookupDynamic and kin, honouring
@@unscopables; a found function is called with the object as this).
A sloppy function with simple parameters that uses arguments gets a
mapped arguments object: its parameters are kept in the environment
and arguments[i] reads and writes their slots until unmapped. None of
this costs anything in functions that use none of it.

**Interpreter** (`Js.Interpreter`): one value stack of fixed capacity
holds every frame's registers (so pointers handed to natives stay
valid) and a fixed frame array bounds recursion (RangeError beyond). A
call passes callee, this and arguments in consecutive registers and the
callee's frame begins at its arguments; JS-to-JS calls continue in the
same loop, calls from Pascal re-enter it. Property access sites have
inline caches: own slot (shape + generation), direct prototype slot,
and property addition (shape transition, guarded by a prototype epoch
bumped when a prototype gains a setter or read-only property or a
prototype changes). Globals have their own caches. Exceptions look up
the frame's handler table (innermost first); a generator's return() is
a return completion that only finally handlers take. Generators, async
functions and async generators run in frames copied into and out of
their suspension object at each yield or await. A property site that
sees several shapes keeps up to three more cache entries (polymorphic,
the oldest replaced after four). Indexed reads and writes of typed
arrays and their length (while %TypedArray%.prototype's length getter
is the original) and for-of over them take direct paths.

Chain entries cover what the receiver's own and prototype checks do
not (`FillChainEntry`, `ChainEntryFor`): a data property or getter
further up the chain, a getter on the direct prototype, and a key that
is nowhere on the chain (an absent entry: undefined, held by the
chain's last object, whose prototype must still be null). They are
checked against the receiver's shape, its prototype, the links walked
again and the prototype shape epoch, which moves whenever an object
that is a prototype gains, loses or changes a property or its
prototype; every object passed has made the key's lazy member first.
An array's length is no shape property, so a chain with an array on it
is never cached for length; other objects' `length` (functions,
array-likes, getters) goes through the site's cache (opGetLength used
to look it up each time). A name read of a primitive string is cached
as String.prototype's own data property (a method), so it no longer
goes through ToObject's path. On YouTube's watch page, of 3.2 million
slow named reads in 10 s, about 960 000 are now chain hits and 914 000
string reads hit; String.prototype's misses are about a thousand. The
page thread's time in those paths hardly moved (about 4 %): the
prototype shape epoch moves often while a page defines its classes, so
some 300 000 chain entries are filled again.

**Collector** (`Js.Heap`): precise, tracing mark-and-sweep with an
explicit mark stack; the marking stops the world, the sweeping is
incremental. It runs only at safe points (loop back edges, frame
entries), so no allocation ever collects; native code keeps values it
holds across calls into JavaScript in the runtime's temporary roots.
The few cells with weak links of their own (shapes, collection
iterators) are kept on a list of their own and swept in the pause;
the rest is swept a slice (4096 cells) per safe point afterwards, the
safe point threshold dropping to zero until it is done, while new cells
go to a fresh list. An explicit collection, or one near the memory
limit, sweeps at once. LongestPause, TotalPause, MarkTime and SweepTime
are measured (TJsEngine.CollectorStatistics). Marking remains a pause
proportional to the live heap (8 ms for the 85 MB gc-large-heap
benchmark): making it incremental needs a write barrier on every store
of a reference into a cell (object slots and elements, environments,
the built-ins' direct element writes), which is the next step. Weak structures: the atom table, shape transitions,
WeakMap/WeakSet (ephemerons: values marked to a fixpoint for live keys),
WeakRef, FinalizationRegistry (cleanup queued as jobs). The next
collection is due at twice what survived up to 64 MiB, 64 MiB more up
to 128 MiB and one and a half times it beyond (`GrowthRoom`: the shop
page's script heap peaked at 358 MB with 180 MB live, 237 MB now; at
least 4 MiB by default),
but with a memory limit no later than a quarter of the way from what
survived to the limit (the garbage between collections is memory the
rest of the process may not have: on britannica.com this took a content
process's script heap peak from 231 to 187 MB);
the memory limit and interrupts are checked at safe points and stop the
script with an uncatchable InternalError.

**Realms of one runtime** share what does not depend on the realm. The
built-ins written in JavaScript (`TJsEngine.EvaluateSharedBuiltin`,
source text marked `SharedText`) are compiled once per runtime
(`Js.SharedScripts`, keyed by the text's identity and file name) and
every realm runs the same `TJsCode`: such code is marked `CodeShared`,
its inline caches are checked against the realm they run in (a global
cache only for this realm's global object or lexicals, an add-property
cache only for a target whose prototype is the cached one), the
collector does not mark a shared cache's holder or prototype (they are
some realm's objects) and clears the entries whose holder died after
marking. Tagged templates are refused in shared built-ins (their
template objects are per realm). The interpreter's register stack and
frame array (2 MB and 5000 frames by default) belong to the runtime
(`TJsStackPool`): a realm takes one when it is entered and gives it back
when it leaves its last frame, so a page of 300 frame realms commits a
few stacks rather than one each. 100 about:blank frames went from
1.36 MB of script heap each (349 MB RSS) to 0.79 MB (212 MB).

**Lazy members** (`Js.LazyMembers`). An embedder's interfaces have
thousands of members of which a page uses a few. A `TJsMemberTable`
lists members by name (ASCII, hashed as atoms are, so a key is found
without making text) and makes one on request; an object made by
`NewLazyMembersObject` (host class prototypes and the global object
are) carries tables with a bit per member, flagged
`ObjectLazyMembers` while any is left. `TJsObject.PrepareKey` makes
Key's member before the key is looked up in the shape: in the
internal methods (GetOwnProperty, Get, Set and its walk, Delete,
DefineData) and in the interpreter's property and global paths; listing
the keys or preventing extensions makes every member left
(`MaterializeLazy`), in table order after those made on demand. A
member is noted made before its table makes it (so what the table
defines on the object does not make it again) and is made once:
deleted afterwards it stays deleted. Property caches stay correct
because a lookup prepares its key on every object of the chain before
it fills a cache: a member made later cannot hide a cached lookup, so
making members leaves the prototype epochs alone
(`TJsRuntime.MakingLazyMembers`). A table may keep cells for an object
(`AddMemberTable`'s two cells, traced by the object).

**Binary data** (`Js.ArrayBuffers`, `Js.Builtins.ArrayBuffer`,
`Js.Builtins.TypedArrays`, `Js.Builtins.Atomics`, `Js.Builtins.Base64`):
ArrayBuffer (resizable, transfer and transferToFixedLength moving the
memory without a copy, detached), SharedArrayBuffer (growable; one
agent), DataView with Float16, the twelve typed array kinds with
Float16Array (integer-indexed exotic objects: canonical numeric keys are
elements or nothing; fixed or length-tracking windows, out of bounds
after a shrink or detach), %TypedArray% with all its methods working on
the bytes (moves between same kinds, numeric sort without a comparator),
Atomics (single agent: wait throws as on a main thread; waitAsync's
promises wait in the runtime's waiter list, keyed by the element's
address, until a notify of the same element settles them with "ok" or
a finite timeout's timer with "timed-out"), Math.f16round,
and Uint8Array base64/hex. A buffer's block counts towards the heap and
may be the host's memory (freed through the host's procedure).

**Modules** (`Js.ModuleRecords`, `Js.Modules`): every import and
export form, import attributes (`with { type: "json" }` for JSON
modules), namespace objects, live bindings (an import reads the
exporter's environment slot through opGetImport), cycles (module
environments exist from compilation; linking runs each module's
initializer, which makes its hoisted functions), top-level await (the
body of a module that awaits is an async function; evaluation follows
the specification's asynchronous module steps), import.meta (url,
resolve, plus what the host adds) and import(). The host resolves
specifiers (default: "./" and "../" against the referrer) and fetches
sources (TJsModuleFetch.Succeed or Fail, at once or later); the module
map fetches each key once. Linking and evaluation run as a job after a
graph has loaded. The js shell runs `.mjs` files and `-M` as modules,
reading imports from files.

**Embedding** (`Js.Engine`): `TJsEngine` (one realm) with Evaluate /
TryEvaluate, Call, Construct, RunJobs (the microtask queue), host
functions (plain callbacks with a magic number, or methods of objects),
host classes (`DefineClass`: constructor, prototype, instances carrying
native data with a finalizer and a trace hook for the JavaScript values
the host keeps alive), Protect/Unprotect for values held across calls,
MemoryLimit, Interrupt (any thread), CollectGarbage and heap statistics;
binary data without copies (NewArrayBuffer, NewArrayBufferFrom,
NewExternalArrayBuffer, NewTypedArray, NewUint8Array, BufferSourceData,
DetachArrayBuffer, IsArrayBuffer, IsTypedArray; natives use
Js.ArrayBuffers and Js.Builtins.TypedArrays.NewTypedArray; a buffer of
host memory can have a detach key, `HostDetachOnly`, that makes
transfer() refuse it, and a `HostResize` hook through which its host
resizes it: a WebAssembly memory's); modules
(EvaluateModule, ImportModule, ModuleNamespace, and the ModuleResolver,
ModuleFetcher and ModuleMetaHook hooks); HostEnsureCanCompileStrings
as `Realm.CompileStringsCheck` (asked with the source before eval,
indirect eval and the Function constructors compile a string - the
latter's as "function anonymous(...) {...}" -, with the compilation's
kind (`ckEval`, `ckFunction`) and whether the code came from host code
objects; False throws EvalError, whose message is `Realm.CompileRefusal`
if the host set one: libweb's CSP 'unsafe-eval' and Trusted Types);
HostGetCodeForEval as `Realm.CodeForEval` (an object eval or Function is
given may stand for code - Trusted Types' TrustedScript - and is then
compiled as that string; `TJsRealm.GetCodeForEval`). Continuation data
(`Realm.ContinuationData`): a value the host sets, which every job made
while it is set (a promise reaction when then or await registers it,
queueMicrotask) runs with, so it follows code across await -
`TJsRealm.EnqueueJobWithContinuation`; libweb's scheduler.yield
inherits its priority this way.
Uncaught exceptions reach the host as `EJsError` with the stack text.
`Js.Platform` holds the clock and time zone hooks; `Js.SystemClock`
fills them on FreePascalOS from the kernel's clock and the time zone
database (the host tests keep the runtime's).
The engine's own timers (Atomics.waitAsync's timeouts) are kept by each
realm (`TJsRealm.AddTimer`, `CancelTimer`), due on `JsMonotonicTime`'s
clock; the host's event loop asks `NextTimerDue` and calls
`RunDueTimers`, which queues their jobs. A host that schedules tasks
instead sets Js.Platform's `JsTimerAdded`, called for each new timer:
libweb's `Web.Script.EngineTimers` schedules a timer task on the
window's event loop for it (running the due timers, then a microtask
checkpoint); the js shell's loop and the test262 host poll.

Self-hosted built-ins (`Js.Builtins.SelfHosted.RunSelfHosted`) are
compiled once per runtime (`Js.SharedScripts`, keyed by the source
string's identity) and run in each realm with that realm's intrinsics
and native helpers. Symbol.for's registry is the runtime's
(`TJsRuntime.SymbolRegistry`), shared by its realms.

**Built-ins**: Object, Function (and the generator/async function
constructors), Array, String, Number, Boolean, Symbol, BigInt, Math,
JSON, Error and its kinds (with causes and V8-style stack traces),
Map/Set (ordered hash tables whose iterators survive deletions;
getOrInsert and getOrInsertComputed; the Set methods walk this set or
the other's keys by the sizes, as specified), WeakMap/WeakSet/WeakRef/
FinalizationRegistry, Promise (all, allSettled, any, race,
withResolvers, try), Array.fromAsync (written in JavaScript,
`Js.Builtins.SelfHosted`), iterator helpers (`Js.Builtins.Iterators`
has Iterator, Iterator.from with %WrapForValidIteratorPrototype%, and
the methods that consume: reduce, toArray, forEach, some, every, find,
includes; `Js.Builtins.IteratorHelpers` the lazy ones - map, filter,
take, drop, flatMap, chunks, windows, Iterator.concat, zip and
zipKeyed - each a self-hosted generator run to a first `yield` and then
branded with %IteratorHelperPrototype%, whose native next and return
resume it; a return before the first next closes the underlying
iterators, and the helper counts as completed while it does), explicit
resource management (`Js.Disposal` keeps a scope's resources and runs
DisposeResources for the six opDispose* instructions the compiler emits
for `using` and `await using` in blocks, function and module bodies and
for heads; `Js.Builtins.Disposal` has DisposableStack,
AsyncDisposableStack, SuppressedError's use and the iterator
prototypes' Symbol.dispose and Symbol.asyncDispose), Math.sumPrecise
(`Js.Builtins.SumPrecise`: an exact fixed-point sum in units of 2^-1074,
rounded once), JSON.rawJSON and isRawJSON, Reflect, Proxy (every trap's
invariants checked against the target),
Date (proleptic Gregorian arithmetic, ISO and toString/toUTCString
parsing, en-US locale strings), RegExp (see "Regular expressions"
below), RegExp.escape (`Js.Builtins.RegExpEscape`),
globalThis, the URI functions, parseInt/parseFloat, eval,
queueMicrotask, console, Error.captureStackTrace and stackTraceLimit.
Annex B: escape/unescape, the String HTML methods, __defineGetter__ and
its kin, the RegExp statics ($1-$9, input, lastMatch...).
String.prototype.normalize (`Js.Normalization`): UAX #15 over the whole
Unicode 17 tables (`Js.UnicodeTextData`: canonical combining classes,
canonical and compatibility decompositions, Full_Composition_Exclusion;
the composition pairs are derived from them, Hangul is computed), made
into lookup tables on first use; Intl.Collator and localeCompare
compare the NFD forms, so canonically equivalent strings are equal. Intl (ECMA-402; `Js.Builtins.Intl` installs it): the
locale data is CLDR's, made into tables by `scripts/intl-data.py`
(`Js.IntlData.*`: tags and their aliases, likely subtags, supported
values, a few dozen locales' data as "locale:path=text" entries that
differ from the parent's, region hour cycles and day periods, every
language's plural rules); en-US is the default. The shared layers are
`Js.Intl.*`: language tags (parse, canonicalize, maximize/minimize),
options (GetOption and its kin), locales (CanonicalizeLocaleList,
ResolveLocale with the relevant keys, the data locale's parent chain),
exact decimals (rounding modes and increments without doubles), number
formatting (patterns, compact, scientific, currencies, units, signs,
ranges with the approximately sign), plural rules, collation (NFD,
multi-level comparison, numeric, case first, punctuation), calendars
(gregory, buddhist, roc, japanese eras, islamic civil/tabular, persian,
hebrew, coptic, ethiopic, indian; chinese and dangi from the sun and
moon, `Js.Intl.ChineseCalendar`, with related years and cyclic year
names), time zones (offsets, the IANA names
with their primaries, the host's zone through `JsZoneIdentifier` and
`JsNamedZoneOffset` in Js.Platform), date patterns (skeleton matching
over CLDR's available formats, hour cycles, interval formats) and date
formatting (`Js.Intl.DateFormatting`: plain settings - locale,
calendar, numbering system, zone, pattern - so Temporal's
toLocaleString can format with it too; flexible day periods, ranges
split at the greatest differing field). The services, one unit each
(`Js.Builtins.Intl<Name>`): NumberFormat, DateTimeFormat (and the legacy
[[FallbackSymbol]] behaviour of both), Collator, PluralRules,
RelativeTimeFormat, ListFormat, DisplayNames, DurationFormat (exact
sub-second sums; `DurationStringParser` is Temporal's hook for duration
strings), Segmenter, Locale; Intl.getCanonicalLocales and
supportedValuesOf; Number, BigInt and Date toLocaleString,
String localeCompare and toLocaleLowerCase/UpperCase (Turkish, Azeri
and Lithuanian special casing, `Js.Intl.CaseMapping`), Array and typed
array toLocaleString pass their arguments on. Dates write a plain space
before AM/PM, as browsers do (CLDR has U+202F). `Js.Inspect` prints values as Node's util.inspect does, on
one line.

**Several realms.** `TJsEngine.CreateSharing(Parent)` makes another
realm in a runtime (an iframe's window): one heap, objects passed
freely. Closures and native functions carry their `Realm` and every
call is dispatched to it (the interpreter's fast paths fall back to
`Call` for a foreign function; the callee realm notes the caller in
`CallerRealm`, which postMessage takes as its source). `Detach` stops a
sharing realm's roots (its window closed; its functions then run in the
caller's realm) once nothing runs in it: a script that removes its own
iframe keeps its frames, globals and built-ins marked until it returns
(`IsRunning`). After that the realm cannot be entered (`CanEnter`: Call,
Construct and scripts throw a string, Evaluate raises, module fetches
that arrive are dropped) and jobs queued for it are dropped, so nothing
reads its freed globals or shapes. A sharing engine is freed after the
runtime's owner, or its realm and host classes are kept until then.
`EvaluateBuiltin` compiles an embedder's built-ins written in
JavaScript (their sources are marked `Builtin`: Function.prototype.
toString gives native code; a class gives its whole source text, also
one without a constructor of its own, whose default constructor takes
the class's range from its scope). A native function's text is
`function NAME() { [native code] }` only when NAME is an IdentifierName,
optionally prefixed "get " or "set ", or a bracketed symbol name, and
`function () { [native code] }` otherwise. Bound functions and proxies
always take the second form, so no proxy trap runs. Js.BuiltinShapes
lets an embedder shape built-in closures like WebIDL operations: it
lists a shape's keys without materializing lazy members, and
`MakeOperation` takes away construct behaviour and the prototype.
`ForgetNamedProperty` removes an own property whatever its attributes.
Three realm observers serve debugging
tools (nil and free otherwise): `MissingPropertyObserver` (a [[Get]]
answering undefined or a [[HasProperty]] answering false),
`PropertyReadObserver` (each [[Get]] reaching TJsObject.Get) and
`EngineErrorObserver` (each error `ThrowError` makes, not a script's
throw). A not-a-function error names the callee
as V8 does ("a.b.c is not a function"), from the source text at the
call. Math.floor, ceil and round work on the whole double range (the
runtime's Floor gives 32 bits), and assigning an object or array
literal that reads the variable no longer builds it in that variable's
register first (`b = {x: b}`).

Numbers compute what the other engines compute, bit for bit. Math's
transcendental functions are fdlibm, which V8 uses for all of them and
SpiderMonkey for all but sin, cos and tan (those come from the platform's
libm there). The ports were checked bit-exactly against SpiderMonkey's
own fdlibm copy on 30,000 inputs, and they are split by family:
Js.MathTrigonometry has sin, cos and tan with the Payne-Hanek reduction,
so Math.tan(1e300) is a number and not NaN. Js.MathInverseTrigonometry
has atan, atan2, asin and acos. Js.MathExponential has exp, expm1, log
and log1p. Js.MathHyperbolic has cosh, sinh, tanh, acosh, asinh and
atanh. Js.MathRoots has cbrt and two-argument hypot.
Js.FloatWords holds their bit access, and every coefficient is a typed
Double constant, because FPC types an inexact untyped float constant as
Extended and would compute its expression in x87 precision.

`**` and Math.pow use Js.MathPower, Arm's optimized-routines pow as musl
carries it, with its tables (Js.MathPowerTables) written as bit
patterns. It follows the FMA form of that algorithm. Each FMA there only
recovers a product's rounding error, which Dekker's two-product finds
exactly. The result is correctly rounded but for rare cases: 3 of the
632 powers of ten miss by one ulp, where glibc misses 2, and
Math.pow(Math.PI, -100) gives the consensus value.

`%` of whole numbers below 2^53 is an Int64 remainder; any other pair
uses Js.FloatRemainder's exact remainder (the mantissa reduced modulo
the divisor's, 11 exponent bits a step). The runtime's FMod was wrong
once x / y passed 2^53 (1e100 % 10 gave 4.86e83). Number::toString's
shortest digits come from Js.ShortestDigits (Grisu3 with an exact
fallback, below).

Not there yet: structuredClone (a host matter), private names inside
direct eval code, named time zones other than the host's own on the
host, CLDR's full collation tables, other agents (workers sharing
memory with Atomics.wait), SpiderMonkey's date parsing heuristics (two
digit years, written months anywhere); there is no JIT, and the
collector's
marking is neither incremental nor generational.

`make javascript-test` (tools/JavaScriptTest) runs each
`scripts/*.js` (and each `scripts/*.mjs` as a module, its imports in
`scripts/modules`) against the output written in its trailing
`/* expected` comment, checks the embedding API (host functions and
classes, finalizers, protected values, the memory limit, interrupts,
buffers without copies, modules fetched later) and runs
`benchmarks/*.js`, reporting time, the heap's peak, the process's peak
bytes, the collections and the longest pause; `JS_GC_STRESS=1` collects
every 16 KiB to find missed roots.

### Temporal

Temporal (Instant, ZonedDateTime, PlainDateTime, PlainDate, PlainTime,
PlainYearMonth, PlainMonthDay, Duration, Now; the current proposal as
Firefox ships it) is `Js.Builtins.Temporal` and its
`Js.Builtins.Temporal.<Part>` units: one per type, plus Records
(ISO dates and times, epoch nanoseconds as 128-bit integers), Parser
(the ISO 8601 and RFC 9557 grammar), Options, Durations (balancing,
rounding, relative-to arithmetic), TimeZones and ZoneInfo, Calendars,
Formatting and Conversions. Handlers raise `ETemporalError` (a
RangeError or TypeError) or `ETemporalPending` (a script exception is
already set); `TemporalEntry` turns them into thrown values, so the
spec's steps read straight through without checking every call.

**Time zones** come from the system's IANA database: ZoneInfo reads
`tzdata.zi` (names and links), `zone.tab` (which links stay their own
primary identifiers) and each zone's TZif file (transitions and the
POSIX footer rule for later years) through Js.Platform's
`JsReadTimeZoneFile`, by default `$TZDIR` or `/usr/share/zoneinfo`.
On FreePascalOS the system library has the database (`Sys.TimeZones`,
from `/usr/share/zoneinfo/tzdata.zi`): `Js.SystemClock` sets
`JsTimeZoneNames` (every zone and link, zone.tab's marked primary),
`JsFindZone`, `JsZoneOffsetSeconds` and `JsZoneOffsetChange`, and
ZoneInfo's zones then ask it for offsets and transitions instead of
reading TZif files, so the database is parsed once per process.
`Js.Intl.TimeZones` asks the same data for named zone offsets before it
falls back to `JsNamedZoneOffset`, so DateTimeFormat knows every zone
the database has.

**Calendars** other than ISO 8601 are arithmetic, on
`TArithmeticCalendar` (`Js.Builtins.Temporal.CalendarArithmetic`):
dates are (arithmetic year, ordinal month, day) counted in days from
1970-01-01; the base resolves fields with eras and month codes, adds by
month code (constraining a leap month that the target year lacks), takes
differences by a doubling-then-bisection search over years and months
with the "surpasses" comparison of Intl.Era-monthcode, and finds a month
day's reference year (latest in 1900-1972, else earliest in
1973-2035). Subclasses give the start of a year, month lengths and
month codes: Gregorian-year calendars (gregory, buddhist, roc,
japanese with its eras starting mid-year), Coptic-family (coptic,
ethiopic, ethioaa), Persian (33-year rule), Indian, the tabular Islamic
calendars (islamic-civil, islamic-tbla) and Hebrew (molad arithmetic,
M05L as Adar I), islamic-umalqura (the Umm al-Qura month lengths of
1300-1600 AH from ICU's tables, Unicode License, in
`Js.Intl.UmmAlQura`, the civil calendar outside them; DateTimeFormat
uses the same table) and chinese and dangi
(`Js.Builtins.Temporal.CalendarChinese`): years are related ISO years
laid out from Js.Intl.ChineseCalendar's sun and moon (Beijing or Seoul
time), twelve or thirteen months with the leap month coded after the
one before it (M04L), no eras, a year's month starts kept for the last
256 years, months balanced by counting lunations between new years,
and a month-day's leap month that never has the day in 1900-2035 taken
as the common month (with reject a RangeError). The Hebrew calendar's
months are always named in DateTimeFormat, even when asked for a
number (CLDR-15510).

**Locale formatting** (`Js.Builtins.Temporal.LocaleFormat`,
`LocaleValues`): a Temporal object in DateTimeFormat's format,
formatToParts and formatRange, or in its own toLocaleString, keeps only
the fields its kind has, takes the kind's defaults when none is left
(a TypeError when the options named only other fields), must share the
formatter's calendar (ISO dates take the formatter's) and is read in UTC
(plain kinds, their wall-clock time), the formatter's zone (Instant) or
its own zone (ZonedDateTime, where a timeZone option is a TypeError;
`TIntlDateTimeFormat.OwnTimeZone`); year-months and month-days take a
dateStyle as its month width. Duration's toLocaleString is
Intl.DurationFormat's (`FormatDurationLocaleString`, from the internal
fields), and the unit installs DurationFormat's `DurationStringParser`.

`Js.DecimalNumbers` converts decimal text and BigInts to correctly
rounded doubles (used by Number parsing and Temporal's fractional
fields), and doubles to decimal digits exactly (`ExactDecimalDigits`,
rounded half up by `RoundDecimalDigits` for toFixed, toExponential and
toPrecision, at any digit count). Number to string takes the shortest
digits that read back as the same double (ties to the even digit):
Grisu3 (`Js.ShortestDigits`, cached powers of ten made at first use
from `PowerOfTenSignificand`) answers almost every double, and the rare
one it cannot settle goes to the exact search (`ShortestDecimalDigits`,
from 15 digits up over bignums), so 5e-324 is "5e-324".

### Regular expressions

A pattern is read into a syntax tree (`Js.RegExpParser`, over
`Js.RegExpPatternReader`: position, escapes, group names, and the flags
in force), its classes resolved to code point sets as they are read
(`Js.RegExpClassParser`), and the tree compiled
(`Js.RegExpCodeGenerator`) to a program of words (`Js.RegExpProgram`)
for the backtracking matcher (`Js.RegExpMatcher`: an undo stack, a
quantified single character run as a loop, ?, * and + of a body that
cannot match empty compiled to splits without a counter).
`Js.RegExpCompiler` ties them together; a search skips the positions
where no match can begin (`Js.RegExpStartFilter`: first characters, ^
anchor, a prefix of exactly compared characters), and compiled
programs are shared by pattern and flags (`Js.RegExpCache`). The
parser, the code generator and freeing the tree all recurse, so groups
nested past 500 levels are a syntax error; JSON.parse and JSON.stringify
likewise raise a RangeError past 5000 levels of arrays and objects
(`JsonNestingLimit`) instead of overflowing the stack.

The whole ECMAScript 2025 pattern grammar with Annex B's leniency
without u or v: named groups (names with escapes, duplicates in other
alternatives), back references, lookahead and lookbehind, the d, g, i,
m, s, u, v and y flags, and the modifier groups `(?ims-ims:...)`: the
i, m and s flags in force are operands of the instructions they affect
(a character under i that has another case is compared by its
canonical case, any other exactly; ^ and $ carry m, the dot s, \b and
back references i), so the matcher reads only the u flag from the
program. Back references with u or v compare code points.

Unicode 17 (the version test262 is generated from) comes from
`Js.UnicodePropertyData` (and the normalization and case mapping data
in `Js.UnicodeTextData`), written by `scripts/unicode-properties.py`
from the Unicode Character Database (downloaded into
`~/Downloads/sources/unicode-17.0.0`, never committed; the unit is
about 95 KB: code point ranges as compact text). `Js.UnicodeProperties`
reads it: every General_Category value and alias, Script and
Script_Extensions by any value name (Unknown is what no script has),
the binary properties ECMA-262 lists (names matched exactly), the
properties of strings for v (Basic_Emoji, the emoji sequences,
RGI_Emoji), simple case folding (the canonical case with u or v) and
the single-character uppercase (without). Sets are sorted ranges
(`Js.UnicodeRanges`: union, intersection, difference, complement).
Under i a class is closed under case (every code point sharing a
member's canonical case added, from the case tables' groups), before
its complement without v and operand by operand with v, as the
standard's MaybeSimpleCaseFolding has it. A v class is a set
expression: nested classes, &&, --, `\q{...}` strings; one that may
contain strings compiles to an alternation of its strings, longest
first, then its single characters.

## WebAssembly engine

libwasm (`userland/lib/wasm`, units `Wasm.*`, built as `libwasm.so` for
amd64 and arm64 on libsystem alone) runs WebAssembly 3.0 modules: 2.0
(the MVP with mutable globals, sign extension, non-trapping float to int
conversions, multiple values, bulk memory, reference types, fixed-width
SIMD) and the 3.0 additions: extended constant expressions, tail calls,
multiple memories, memory64 and table64, exception handling (and the
legacy form Emscripten still emits: try, catch, catch_all, delegate,
rethrow), typed function references, garbage collection (structs,
arrays, i31, recursive types, subtyping, casts) and relaxed SIMD. It is
portable Pascal, with no assembler, so the same code runs on both
architectures and on the Linux host. The JavaScript `WebAssembly`
object of libweb is built on its interface (`Wasm.Api`; see "The
JavaScript WebAssembly object" below), so libweb and every program on it
link libwasm.

**Features** (`Wasm.Features`): every 3.0 feature, and legacy
exceptions, can be turned off for a module (`WasmCompile(Bytes,
Features)`); with none of them the engine decodes and validates exactly
WebAssembly 2.0, which is how the 2.0 spec suite runs (3.0 makes some
modules valid that 2.0 rejects, and reads limits and offsets as 64-bit
numbers).

**Decoding** (`Wasm.Reader`, `Wasm.Instructions`, `Wasm.Decoder`) turns
the binary into a `TWasmModule` (`Wasm.Module`): the index spaces with
imports first (functions, tables, memories, globals, tags), function
bodies, constant expressions and data as ranges in the module's own
copy of the bytes, and function names from the name section for stack
traces. LEB128 integers follow the spec's rules for overlong and
oversized encodings, names must be well formed UTF-8, and every function
body is decoded instruction by instruction here, so that whatever the
spec calls malformed is found before validation. One reader
(`TWasmInstructionReader`) decodes an instruction and unpacks its
immediates (catch clauses and br_table labels in arrays of the reader)
for the decoder, the validator, the compiler and the constant expression
evaluator alike. Instructions are numbered densely (`Wasm.Opcodes`):
the one byte opcodes, $100 plus the 0xFC ones, $200 plus the 0xFD (SIMD
and relaxed SIMD) ones, $380 plus the 0xFB (GC) ones, each with its
text format name, the kind of immediate, and for instructions of fixed
type a signature that the validator and the compiler share. Value types
are records (kind, nullability, heap type): abstract heap types are
their binary codes as negative numbers, concrete ones type indices. The
type section keeps the defined types (`Wasm.TypeDefinitions`: function,
struct or array, final or not, a supertype, the rec group) beside the
function types the rest reads.

**Validation** (`Wasm.Validator`, `Wasm.ModuleTypes`,
`Wasm.ConstantValidator`, `Wasm.CodeValidator` and its include files)
is the spec's. The type section first: rec groups in order, references
only into the group or backwards, declared supertypes earlier, not
final, of the same kind and matched (parameters contravariant, results
and immutable fields covariant, mutable fields exact), at most 63 deep.
Types are equivalent iso-recursively: each group gets a canonical key
(members by position, outside types by canonical index), the first group
with a key is canonical, and every concrete heap type in the module is
rewritten to its canonical index, so type equality is record equality
afterwards. Subtyping (`Wasm.Subtyping`) is shared with the run time
through a small type context (a module's types or a store's). Then
limits (65536 pages for i32 memories, 2^48 for i64 ones), imports and
definitions, constant expressions (constants, ref.null, ref.func,
global.get of an immutable global defined earlier, i32 and i64 add, sub
and mul, and the allocating GC instructions), segments with their
address types, the start function, and every body with the appendix's
algorithm: an operand stack of types and a control stack; after an
unconditional branch the stack is polymorphic, and a reference popped
from it has a bottom heap type that matches every heap type; values
match by subtyping; locals of non-nullable types must be set before
they are read (a block forgets what it set when it ends); try_table's
catch clauses name labels outside it. The errors are `EWasmMalformed`
and `EWasmInvalid` with the reference interpreter's messages, then
`EWasmLinkError`, `EWasmTrap` and `EWasmResourceError` later on
(`Wasm.Errors`): one class each for the JavaScript errors they become.

**Compiled code** (`Wasm.Code`, `Wasm.CodeEmitter`, `Wasm.Compiler` and
its include files). A frame is an array of 64-bit slots: the
parameters, the declared locals, hidden locals for legacy catches, then
the operand stack (a v128 takes two slots). The validator knows the
stack's height at every instruction, so every operand has a fixed slot,
and the compiler turns the stack machine into slot code that names its
operands like registers: i32.add becomes "slot A := slot B + slot C" in
one 16-byte instruction (an operation, a 16-bit extra immediate, three
32-bit operands). A local.get copies nothing: its operand reads the
local's slot until the local changes or a block boundary comes; a small
constant waits to be written until something needs it in a slot; a
result that local.set stores is written to the local directly. Branches
are code indices with the values they carry moved to the target's slots
when they are elsewhere. A few fusions cut dispatches in hot loops: a
comparison followed by br_if or if is one compare-and-branch, and i32
(and some i64) operations with a constant operand take it as an
immediate. A callee's frame begins at the caller's argument slots, so a
call copies nothing and its results land where the arguments were; a
tail call moves its arguments to the frame's first slot and the callee
takes the frame's place. Code after an unconditional branch is not
compiled. At every call, back edge, allocation and throw the compiler
records a safepoint: the slots holding references the collector traces
(the any, eq, struct, array, i31 and exn hierarchies, and extern, which
may also hold an embedder's pointer; not the func hierarchy, whose
values are function instances the store owns). A try or try_table
becomes a handler over the code of its body with its catch clauses
(the instance's tag or catch-all, where the payload goes, the target);
handlers chain to the one around them, a delegate to its target label's
handler; a clause aimed at the function's own label goes through a
returning stub. Memory instructions on memory 0 of an i32 memory keep
the interpreter's fast path; any other memory and every memory64
access become generic operations (`Wasm.MemoryAccess`), and table
instructions on a table64 carry a flag.

**The interpreter** (`Wasm.Interpreter` and its include files by group,
`Wasm.Simd`, `Wasm.Numerics`, `Wasm.GcOperations`, `Wasm.Unwinding`) is
one loop and one case statement over dense operation numbers in a
single procedure, so the instruction pointer, the frame and memory 0's
address and length stay in registers. WebAssembly calls do not recurse
in Pascal: a call pushes the caller's frame record on the store and
goes on in the callee, so deep recursion is limited by the store (call
depth and stack slots, then "call stack exhausted") and never by the
host thread's stack; tail calls do not push at all, so a million deep
tail recursion runs in one frame. Host functions are called with the
frame pushed. A trap jumps to one place that builds the stack trace
(function index and name, byte offset in the module) from the frame
records. A thrown exception is looked for in the handlers of the frame
that threw and then of each caller, popping frames, up to the first
host boundary, where it leaves as `EWasmException`; one a host function
raises is caught around the host call and thrown on in the caller.
Traps are never caught. Loads and stores check the effective address
against the memory's length without overflow (64-bit address plus
64-bit offset included); memory may move when it grows, and the
interpreter reloads its address after calls, memory.grow and generic
memory operations. Floating point follows IEEE 754 with the exceptions
masked around execution (the -CE checks of arm64 then never fire): f32
arithmetic is done in single precision, rounding to integers (ceil,
floor, trunc, nearest) works on the bits, min and max order the zeros
and propagate NaNs as the spec says, sign operations never touch NaN
payloads, and 64-bit integers convert to f32 with a single rounding.
Shifts and rotations take their counts modulo the width explicitly.
SIMD lanes are done lane by lane with operands read before the result
is written, since a result may share slots with an operand. Relaxed
SIMD behaves as the spec's deterministic profile: every relaxed
instruction as its plain counterpart (swizzle, trunc_sat, bitselect,
min, max, q15mulr_sat_s), multiply-add not fused (the product is
rounded, then the sum), the i8 dot products signed times signed with
the pairs added with saturation.

**The store** (`Wasm.Runtime`) holds function, table, memory, global and
tag instances and module instances, owns them until it is destroyed,
and is meant to be one per agent: there is no global mutable state.
Types are canonical per store (`Wasm.TypeRegistry`): each rec group is
registered by its key with outside references as store type ids, so
equivalent types of different modules are one type; a host function's
type is a group of one final function type. Each store type records its
supertype chain, so a run time subtype test (call_indirect, ref.test,
ref.cast, br_on_cast, import matching) is one comparison, and for
structs and arrays the layout and the traced fields. The run time's
types (functions, globals, tables, tags) name store type ids. Modules
are reference counted (an embedder's handle, and each instance).
**Instantiation** (`Wasm.Instantiation`) is the spec's order: the
module's types registered and imports matched (a function's type a
subtype of the import's, limits and address types, globals equal when
mutable and a subtype when not, tags by type; a link error makes
nothing), the instance allocated with tables filled by their
initializers and globals and element references evaluated (no
collection meanwhile), then active element and data segments applied
one by one with bulk memory semantics (a segment that does not fit
traps and the earlier ones stay written), then the start function.

**Garbage collection** (`Wasm.GcHeap`, `Wasm.PointerTable`,
`Wasm.GcOperations`). Structs, arrays, exceptions and boxes for host
values in the any hierarchy live in the store's heap; objects never
move. A reference is a 64-bit word: 0 is null, an odd word an i31 (its
31 bits shifted left by one, plus one, so equal i31s are equal words),
an even one a heap object, a function instance (func hierarchy) or, in
the extern hierarchy, a pointer the embedder owns; the heap's table of
live objects tells its own pointers apart without trusting bits, and
embedder pointers must be even. any.convert_extern boxes a host pointer
(i31s and objects pass unchanged); extern.convert_any unboxes it again,
so values round-trip. Struct fields take a slot each in operand order
(struct.new copies its operands as they are, field accesses carry byte
offsets and access kinds in the compiled code); array elements take
their storage size (i8, i16, ...). Collection is mark and sweep with
mark epochs, started when enough was allocated since the last one
(Options.CollectionThreshold, at least the live size) and only at
allocations, which are safepoints: the running frame is recorded first.
The roots are the store's globals, tables of traced types and element
segments, the slots of every suspended frame by its safepoint map,
pinned objects, exposed objects and exceptions in flight (pinned by
`EWasmException`). The heap's size is capped (Options.MaximumHeapBytes);
an allocation that does not fit after a collection traps with "out of
memory".

**The embedder's interface** (`Wasm.Api`): `WasmCompile` (bytes to a
module or an error, with optional features), `WasmValidate`, import and
export descriptors with their types (tags too), `WasmInstantiate` (one
external value per import) or `WasmInstantiateWith` (a resolver),
`WasmCall` with `TWasmValue` arguments, host functions as methods with
typed arguments and results that may raise to unwind and may call back
in (`WasmNewHostFunctionOfType` makes one of a module's own type id, from
`WasmModuleTypeIds`, so an import of a type in a rec group or with
supertypes links; `WasmStoreValueType` maps a module value type to the
store's), and checked access to globals, tables and memories. A memory's
`OnGrow` tells the embedder after each successful grow (an ArrayBuffer
over the old memory has to be detached). `OnInterrupt` is asked every
`InterruptInterval` back edges, calls and tail calls and can stop
runaway code with a trap of kind `tkInterrupted`. Memories are capped by
Options.MaximumMemoryBytes. For WebAssembly.Tag and Exception:
`WasmNewTag`, `WasmTagType`, `WasmNewException`, `WasmExceptionTag`,
`WasmExceptionPayload`, `WasmThrow` and `WasmThrowException` (raise
`EWasmException`, which a host function does to throw into its
caller); an exception leaving WebAssembly is `EWasmException` with Tag,
Payload and Reference (the exnref, pinned while the Pascal exception
lives). A JavaScript exception crossing into WebAssembly is thrown with
the JavaScript layer's own JSTag (a tag with an externref parameter),
so catch_all and catch of that tag see it. For references:
`WasmClassifyReference` (null, i31, struct, array, exception, boxed host
value, function, host value), `WasmMakeI31` / `WasmI31Value`,
`WasmInternalize` / `WasmExternalize`, `WasmValueMatchesType` (what
ToWebAssemblyValue checks), and reading and writing struct fields and
array elements.

The collector and the embedder's: every object handed to the embedder
(call results, host function arguments, values read through the
interface, exception payloads) is exposed and stays alive until the
embedder's next trace; `WasmPin` / `WasmUnpin` (counted) keep objects
regardless; an embedder without a tracing collector pins what it keeps
and calls `WasmForgetExposed` now and then. A tracing embedder (the
JavaScript engine) either (a) at each of its collections calls
`Store.EnumerateReferences(Visitor)`, which gives every embedder pointer
the store keeps alive (externrefs in tables, globals, segments, frames
and inside reachable objects, boxed host values), and keeps them all,
which is simple but leaves a cycle through both heaps alive until the
store goes; or (b) traces through both heaps: `Store.BeginHostTrace`
marks what the store's own roots and pins reach and reports the
embedder pointers found; for every wasm reference its own marking
reaches (a wrapper object holding it) the embedder calls
`Store.TraceFromHost(Reference, Visitor)`, which marks on and reports
more pointers; when its marking is complete, `Store.EndHostTrace`
forgets exposed objects the host no longer reached and frees every
unmarked object. No WebAssembly code may run between Begin and End.
`EnumerateHostData` visits host functions' data.

**Tests.** `make wasm-test` (tools/WasmTest, part of the host tests)
compiles small modules written in the text format for each feature
area of 2.0 and 3.0, checks the traps, host functions, import matching,
memory growth notifications, the references a collector sees, the
interrupt hook, objects surviving many collections in globals, locals,
operands and the host's hands while the garbage goes, the host trace
protocol and pins, and exceptions leaving to, thrown by and passing
through host functions; instantiates a sample module given as
`WASM_SAMPLE`; and prints the interpreter's speed: about 30 to 40
million calls a second on recursive fib(30), one to two and a half
billion WebAssembly instructions a second on tight integer and memory
loops, and two million struct allocations a second with collections,
on the development machine. `make wasm-spec-test` (tools/WasmSpecTest,
not part of `make test`) runs the official spec test suite of release
2.0 with the 2.0 features, downloaded into `~/Downloads/sources/wasm-spec`
and never committed: all 148 files of test/core and test/core/simd
pass, 53,984 assertions. `make wasm-spec-test-3` runs release 3.0 (the
wg-3.0 tag, downloaded into `~/Downloads/sources/wasm-spec-3.0`): test/core
with its feature directories (gc, exceptions, memory64, multi-memory,
relaxed-simd, simd, bulk-memory) and test/legacy/exceptions, all 262
files, 65,214 assertions; `--gc-stress` collects at every allocation
(they pass that way too). WasmSpecTest has its own parser for the text
format (folded and flat instructions, abbreviations, numbers rounded
exactly, `module binary`, `module quote`, `module definition` and
`module instance`) and the .wast script commands (with `either` results,
`assert_exception` and the reference patterns of 3.0), with the
`spectest` host module. The text front end reads WebAssembly 3.0: value
types are kept in their binary encoding (`WasmText.Types`), type
definitions with structs, arrays, subtypes and recursion groups
(`WasmText.TypeDefinitions`), implicit type uses reuse only a final
function type alone in its group, and the instructions of every 3.0
proposal are encoded (exception handling with the legacy `try` too,
tail calls, typed references, GC, memory64 and table64, multiple
memories, relaxed SIMD); annotations are skipped. `--parse-only` only
checks that every module encodes (and every text module an
`assert_malformed` expects to fail does not), and `--dump DIRECTORY`
writes the encoded modules out. The runner caps its address space (8
GiB), memories (1 GiB) and the heap (512 MiB).

**Not done yet**: collecting instances, functions and tags before the store
goes away (only heap objects are collected); a faster path for memory64
and non-zero memories (generic operations now) and for struct and array
accesses (calls into `Wasm.GcOperations`); streaming compilation and
caching compiled code; a faster SIMD path than lane by lane; shared
memories and threads, stack switching and the other post-3.0 proposals.

### test262

`make test262` (tools/Test262, not part of `make test`) runs test262,
the ECMAScript conformance suite, from a checkout downloaded by hand
into `~/Downloads/sources/test262` (`TEST262=` another one, `FILTER=`
path prefixes under `test/` such as `built-ins/Array`,
`TEST262_FLAGS=--list` for every failure with its error, `--groups` for
the pass rate of every second-level directory). The runner is split
into the frontmatter reader (`Test262.Frontmatter`: includes, flags,
negative phase and type, features), the harness files read once
(`Test262.Harness`), the host (`Test262.Host`: `print` and `$262` with
createRealm (another realm sharing the runtime, as frames do),
evalScript, detachArrayBuffer, gc and global; modules are files, so
`./x_FIXTURE.js` loads beside the test), one test's execution
(`Test262.Execution`: a fresh engine per variant, non-strict and strict
unless the flags say otherwise, modules once; harness first, then the
test, then the job queue; a parse error is a script that does not
compile, a resolution error a module graph that fails before the test
module runs; asynchronous tests pass by printing
`Test262:AsyncTestComplete`), the scheduler (`Test262.Scheduler`), the
known failures (`Test262.Expectations`), the skips (`Test262.Skips`)
and the report (`Test262.Reporter`: totals, the pass rate per
directory, the unexpected failures and the newly passing tests).

Each test is forked from the runner into a child that writes one line
back through a pipe; a crash fails only that test, and a child past the
time limit (10 s) is killed. The host is shared and has no swap, so
each child is held to an address space cap (`--memory`, 512 MB, with
RLIMIT_AS; the engine's heap limit is half of it so a runaway test
usually ends with the engine's "Out of memory" error) and a CPU time
limit, and the runner starts no more children than half the cores
(`--jobs`) and than fit in half the available memory. The whole suite
(about 51,000 tests run) takes about a minute.

`tools/Test262/expectations.txt` lists the tests known to fail, by
directory, each with the error it failed with when the list was written
(`make test262-expectations` rewrites it from a whole run); the run
fails only on a failure the list does not have, and names the listed
tests that pass now. `tools/Test262/skipped-features.txt` lists the
stage 3 proposals not implemented (each with why); the runner also
skips what this host cannot give: other agents (`$262.agent.start`,
broadcast, getReport and the helpers over them: no concurrent agents)
and CanBlockIsTrue (the main thread cannot block in Atomics.wait).
`$262.agent` itself is there for the one agent (`Test262.Agent`:
setTimeout, also as a global, monotonicNow, sleep); after the test the
host's event loop runs the jobs and timers (its own and the engine's)
for up to 5 s.
`$262.IsHTMLDDA` is a function with the engine's [[IsHTMLDDA]] flag
(`ObjectHtmlDda`: typeof "undefined", ToBoolean false, loosely equal to
null and undefined - libweb's document.all). Standard features the
engine lacks are not skipped: their failures are in the expectations.

### The JavaScript WebAssembly object

The WebAssembly JavaScript Interface and Web API in libweb, with the
WebAssembly 3.0 features: the `WebAssembly` namespace with validate,
compile, instantiate (bytes or a Module), compileStreaming and
instantiateStreaming (all with the compile options of the JS string
builtins), the JSTag attribute, the interfaces Module (exports, imports,
customSections), Instance, Memory (buffer, grow, toFixedLengthBuffer,
toResizableBuffer), Table (length, get, set, grow), Global (value,
valueOf), Tag, Exception (getArg, is, stack) and the errors CompileError,
LinkError and RuntimeError. Every window and frame has it, and every
worker's global scope - dedicated, shared and service workers alike, all
realms of a window's runtime - has one of its own: `natives.wasmInstall(scope)`
(called by platform/65-workers.js when it makes a scope) runs the
platform scripts (every `platform/5x-webassembly*.js`) in the scope's
realm with natives made in that realm (which carry their window's
context), so a worker's Modules, Tags, Exceptions, promises and errors
are its realm's (`e instanceof TypeError` holds there).

**Two halves.** `platform/57-webassembly.js` is the WebIDL side:
argument counts, dictionaries read member by member in the standard's
order (each converted as it is read, which the tests watch with
getters), `[EnforceRange] unsigned long` and the address values of
memory64, the instantiate overloads, "read the imports" (each import's
module looked up again - after the builtin sets and string constants -,
the kind checked: a callable, a Global or a value of the right type, a
Memory, a Table, a Tag, else a LinkError), promises settled in tasks of
their own (the bytes copied at the call), and the streaming checks
(Content-Type exactly `application/wasm`, a CORS-same-origin response,
an ok status, a body not yet used, read through fetch's own internals so
a page replacing Response.prototype changes nothing). The errors are
native error constructors of their own (callable without new, Error as
their prototype, no toStringTag). `platform/58-webassembly-exceptions.js`
adds Tag, Exception and JSTag with the helpers 57 leaves in
`internal.webassembly`. The engine side is Pascal: `Web.Script.NativeWasm`
(registration, modules, instantiation and the table of natives) with
`NativeWasmStorage` (memories, tables, globals), `NativeWasmExceptions`
(tags, exceptions) and `WasmStringBuiltins`; `Web.Script.WasmObjects`
(the objects that carry engine objects, memory buffers, errors),
`Web.Script.WasmValues` (values and calls both ways),
`Web.Script.WasmHostValues` (JavaScript values as host references),
`Web.Script.WasmReferences` (Exported GC Objects and Exception objects)
and `Web.Script.WasmAgents` (the store and what is kept with it).

**The store is the agent's.** `TWasmAgent` subclasses libwasm's
`TWasmStore`, one per top-level context: its frames and its dedicated
workers are realms of the same runtime on the same thread and share it;
a shared or service worker's agent has a window and a store of its own.
It is made when a realm of the runtime first uses WebAssembly and freed
when the top-level context goes (before its engine, whose objects then
only release what they held). Beside the store it keeps the JS API's
caches - one JavaScript object per function, memory, table, global and
tag, so `instance.exports.f === instance.exports.f` and a memory exported
twice is one Memory object (a worker's realm, an agent of its own in a
browser, has caches of its own: WebAssembly.JSTag is a Tag of its realm
there) -, the weak caches of the collected heap's objects (one Exported
GC Object per struct or array, one Exception per exception object), the
current buffer of each memory, the JavaScript exception tag, and per
realm the prototypes and error constructors its platform scripts
registered (`wasmRegister`, which also files the realm under its agent:
natives find their agent by their realm, `AgentOfRealm`).

**Objects.** Module, Memory, Table, Global, Tag and Exception objects are
host objects whose native data is the engine's object, with the
registered prototypes (or `new.target`'s, for subclasses); the host
class is the brand, so an object made with
`Object.create(WebAssembly.Memory.prototype)` is refused. A Module object
holds a reference to its compiled `TWasmModule` and releases it when
collected; its compile options are the platform script's (a WeakMap,
copied with a clone). structuredClone and postMessage to a frame or a
dedicated worker (one agent) make a new Module object of the same
compiled module (a clone hook of the platform script; the window's
clone runs for a worker's messages too, so a message to a worker that
had Modules in it is adopted into the worker's realm before it is
delivered, `internal.adoptModules`); serializing one for another heap -
a shared or service worker, BroadcastChannel, storage - is a
DataCloneError, as the standard has it for another agent cluster.
Instances are ordinary objects of the Instance class whose exports
object (null prototype, read-only enumerable properties, not
extensible) is made once; an exported tag is its Tag.

**Exported Functions** are native functions of the realm that first
needed them: name the function's index, length its parameter count,
Function.prototype as their prototype, not constructors. A call
converts the arguments with ToWebAssemblyValue, runs `WasmCall`, and
gives undefined, the one value, or an array of several (i64 as BigInt);
a v128 or exnref in the type is a TypeError. **Imported JavaScript
callables** become host functions of the module's own type id (its rec
group and supertypes kept, `WasmNewHostFunctionOfType`) whose data is
the callable; calling one converts the arguments, calls with this
undefined and converts the result (an iterable for several results).
Calls nest both ways (an import calling an export calling an import) as
far as the store allows. Several values are converted in two passes:
the numbers (whose conversions run JavaScript: valueOf) and the type
checks of the references in order, then the references are made (which
allocates boxes nothing marks until WebAssembly holds them). Values only
Pascal holds while JavaScript may run are pushed as temporary roots.

**Values.** ToWebAssemblyValue: i32 by ToInt32, i64 by ToBigInt64, f32
rounded to single precision, f64; references by hierarchy - func: null
or an Exported Function of a matching type; any: a Number that is an
integer in the i31 range (not -0) is an i31, an Exported GC Object its
struct or array, any other value a host value (boxed in libwasm's heap,
`WasmInternalize`), and the result must match the type (an i31 is no
structref, a host value only an anyref, null only a nullable type);
extern: the same, externalized - so `any.convert_extern` of the number
5 is an i31, as the standard has it. A mismatch is a TypeError (a
LinkError for a global import, as "read the imports" has it). ToJSValue:
an i31 is a Number, a struct or array its Exported GC Object, a host
value the value itself. The value type names of Global, Table and Tag are
the JS API's (i32 ... externref, anyfunc) and, as engines take them,
funcref, anyref, eqref, i31ref, structref, arrayref, nullref, nullfuncref,
nullexternref and exnref (no exnref global or table can be used from
JavaScript).

**Host words.** libwasm reads a reference word as null (0), an i31 (odd),
an object of its heap, or else a pointer the embedder owns, which must
be even (`Web.Script.WasmHostValues`). A JavaScript value is a NaN-boxed
word: objects, strings, symbols, BigInts, undefined and false are even
and are their own host word (null is the null reference). A number is
never its own word - an integer's or a double's bits may be odd, zero
(+0) or look like a heap address - and neither is true (odd): numbers in
the i31 range become i31s, every other number and true goes into a box,
a small cell of the JavaScript heap whose word is its address under the
integer tag (free in host words, since numbers are never there
otherwise). Decoding undoes it, so every value - 3, 2^31+1, 4.5, -0, NaN,
true - comes back the same (`Object.is`) from any place WebAssembly keeps
it: struct fields, arrays, globals, tables, exception payloads, the any
hierarchy.

**Exported GC Objects** (`Web.Script.WasmReferences`) are exotic objects
with no properties: the prototype is null and cannot be set, they are
not extensible and cannot be made so (Object.preventExtensions, seal and
freeze throw: libjavascript's integrity operations throw when an exotic
object refuses), reads give undefined, writes and deletions are
TypeErrors; typeof is "object", and they are Map and WeakMap keys like
any object. One per struct or array, while either lives.

**Two collectors, one trace.** The agent is a root provider of the
JavaScript heap and follows libwasm's tracing protocol b: when a
collection starts it marks its caches, buffers, registered prototypes
and the callables behind host functions (`EnumerateHostData`) and calls
`Store.BeginHostTrace`, which marks what the store's own roots reach
(tables, globals, element segments, the live slots of suspended frames
by the compiler's safepoint maps, pinned objects such as an exception in
flight) and gives every host word it meets to the marking (a box marks
itself, a value its cell). An Exported GC Object or an Exception, when
the marking reaches it, calls `Store.TraceFromHost` for its object, which
marks on in libwasm and gives more host words back. When marking is
done (the weak processors' last phase) the wrappers left unmarked leave
the caches and `Store.EndHostTrace` frees every object of libwasm's heap
nothing reached. So a struct holding a JavaScript object that holds the
struct's wrapper is garbage like any cycle, an object only WebAssembly
holds keeps the JavaScript values in it, and libwasm's own collections
(it collects by itself as it allocates) keep what JavaScript holds: a
wrapper's object stays exposed for as long as the wrapper is traced.

**Exceptions.** A Tag is a tag of the store: made by `new
WebAssembly.Tag({ parameters })`, imported (the import kind "tag", a Tag
object required) and exported. An Exception is an exception object of
libwasm's heap: `new WebAssembly.Exception(tag, payload, { traceStack })`
(not of JSTag; v128 and exnref payloads refused), getArg(tag, index) -
the tag first, as engines and the tests have it -, is(tag), and stack
(a string with traceStack, else undefined). A WebAssembly exception
leaving WebAssembly (`EWasmException` out of `WasmCall` or a start
function) becomes its Exception, the same object every time
(`ThrowEscapedException`); an exception thrown by an imported callable
or by a conversion of its result goes into WebAssembly as a WebAssembly
exception: a WebAssembly.Exception is its own exception object again
(`WasmThrowException`), any other value an exception of the agent's
JavaScript tag (`WebAssembly.JSTag`, made on first use: (externref) ->
()) with the value as its payload, which catch_all and catch $JSTag see
- and leaving WebAssembly again an exception of that tag is its value.
So a JavaScript exception crosses WebAssembly frames unchanged (the same
object after throw_ref), an Exception rethrown from JavaScript is the
same exception to WebAssembly, and a trap stays a trap (catch_all never
sees it; once it has become a RuntimeError in JavaScript it is a
JavaScript exception like any other). Only the watchdog's termination
unwinds WebAssembly frames uncatchably (`EWasmScriptException`).

**Address types.** Memory and Table descriptors take `address: "i64"`
(memory64, table64): sizes, maxima, deltas and indices are then BigInts
both ways (AddressValueToU64: ToBigInt, a TypeError outside 0 .. 2^64-1,
`wasmToAddress`), Numbers for "i32" as before; the memory and table types
built carry the address type, and a module's i64 memory or table import
needs an i64 one.

**String builtins.** Compiled with `{ builtins: ["js-string"] }`, a
module's imports from `wasm:js-string` that name a builtin - cast, test,
fromCharCodeArray, intoCharCodeArray, fromCharCode, fromCodePoint,
charCodeAt, codePointAt, length, concat, substring, equals, compare - are
the engine's: host functions of the builtins' own types (each a rec
group of its own, the i16 array's too, registered from a module of just
those types) working on the JavaScript strings externrefs hold; with
`importedStringConstants: "m"` every import of module m is a string
constant, its name. Both are checked at compile time (an import of the
wrong type is a CompileError), left out of Module.imports, and looked up
before the import object. A value that is no string, an index out of
range and the like trap.

**Memory buffers.** A memory's buffer is an ArrayBuffer over the
memory's own bytes (libjavascript's external buffers) with a detach
key: `HostDetachOnly` makes transfer() and transfer lists refuse it. A
growth - memory.grow from script or from WebAssembly, even by 0 pages -
reaches the agent through `TWasmMemory.OnGrow`, which detaches the
buffer before the old bytes are freed; the next `buffer` is a new one
over the new bytes. toResizableBuffer gives a resizable buffer instead
(its maximum the memory's): it follows the memory's growth, and its
resize() grows the memory by whole pages through libjavascript's
`HostResize` hook (a length that is not a page multiple, or smaller, is
a RangeError).

**Errors.** A module that does not decode or validate is a
CompileError ("WebAssembly module is malformed/invalid: reason @+offset"),
a failed link a LinkError, a trap a RuntimeError whose stack begins with
the WebAssembly frames ("at name (wasm-function[i]:0xoffset)") before
the JavaScript ones, call stack exhaustion (the store's depth or slots)
a RangeError, a memory or table that cannot be had a RangeError, a
shared memory a TypeError (no threads yet).

**CSP.** Compiling (the Module constructor, compile, instantiate with
bytes, the streaming functions) asks `CspBlocksWasm`: a script-src (or
default-src) without 'unsafe-eval' or 'wasm-unsafe-eval' refuses it
with a CompileError and reports a violation of script-src with the
blocked URI "wasm-eval", as eval's are reported; validate is not
compilation and still answers.

**Long work.** The store's interrupt hook (asked every million back
edges and calls) answers the runtime's `InterruptRequested`, which the
slow script watchdog sets for an entry running longer than its limit: a
module looping for ever traps with `tkInterrupted`, and the Exported
Function that called in turns that into the engine's uncatchable
termination, so it ends exactly as a looping script does (a try around
the call does not stop it, the console says the script was stopped, the
page's next scripts run). Page code, WebAssembly included, does not
answer the browser's pings (`NoteLongWorkStep` is for the engine's own
work of known length): a renderer busy in a module is shown as not
responding after the hang timeout, while the browser and its other tabs
go on, since the browser never waits for a renderer (its sends never
block, its IPC thread keeps what a renderer does not read).

**Tests.** WebScriptTest's `webassembly.js` assembles modules with a
small encoder and checks the surface, conversions, multiple results,
traps and their stacks, call stack exhaustion, exceptions through
WebAssembly, re-entrant calls, memories (buffers detached by growth
from both sides, transfer refused, resizable buffers), tables,
globals, externrefs kept through collections, structured clone, a
Module sent to a dedicated worker, the promises (settled later) and the
streaming functions over Response objects and the bed's fetch
(`/module.wasm`); `webassembly-references.js` the Exported GC Objects,
the type checks, i31 numbers, 27 kinds of values (odd numbers, -0, NaN,
true, symbols, BigInts, structs ...) through every place an externref is
kept, objects kept by each collector for the other, a cycle through both
heaps collected (WeakRef), the string builtins and constants;
`webassembly-exceptions.js` Tag, Exception and JSTag, JavaScript values
caught by catch $JSTag and catch_all and rethrown unchanged, exception
identity both ways, traps not caught, memory64 and table64, and all of
it in a dedicated worker; WebScriptTest.WasmLifetime counts libwasm's
heap and the wrapper cache from Pascal (structs freed with their
wrappers, cycles freed in one collection, a struct a global holds kept,
libwasm's own collection keeping what JavaScript holds). All of it also
passes with `JS_GC_STRESS=1`. The watchdog tests stop a looping module
and one called again from a catch; WebLoadTest's security tests check
the CSP cases. The official tests, on the host: WPT `wasm/jsapi` (a
WebScriptTest bed with the real testharness.js, every `.any.js` but
idlharness, JSPI and ESM integration) passes 1002 of 1061 - the failures
are type reflection (WebAssembly.Function, the type() methods, the
"minimum" descriptor member: 51), shared memories (6), the module
source intrinsics of ESM integration (3) and getArg's index conversion,
where WPT expects a RangeError and the IDL's [EnforceRange] (and the
spec's own copy of the test) a TypeError; the WebAssembly 3.0 spec's
`test/js-api` copy (with the memory64 and table64 cases and JSTag's
test) passes 1058 of 1062 (Exception.length, which it expects as 1 and
WPT as 2; a Global setter called without an argument, likewise
contradicted by WPT; a shared memory; the limits test compiling a
million types runs out of time). `wasm/webapi`, through webbrowse
against WPT's own server, passed all but JSTag in its IDL test before
JSTag existed.

hCaptcha's demo page loads its checkbox frame's hsw.js, whose embedded
module (about 1 MB, 198 imports, 24 exports) compiles and is
instantiated in the frame at load, without errors.
