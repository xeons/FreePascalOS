# Web engine: workers, storage and WPT

<!-- summary: Workers, caches, service workers, web-platform-tests, IndexedDB, Cache API -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Workers, caches and service workers

Shared and service workers belong to no single page, so each runs in a
**worker agent** (`Web.Workers.Agents`): an event loop, a fetcher over
the starting page's network context and a window-less navigable whose
document is empty and at the worker script's URL (so of its origin),
scripted like a page. The worker's global scope is a realm of that
window's runtime made by 65-workers.js's runner, as a dedicated
worker's is of its page's; timers, fetch, crypto and messaging are the
host window's. The agent's loop is a **satellite** (`Web.EventLoop`,
`MakeSatellite`): every other loop of the thread runs one of the
satellites' ready tasks after each of its own, counts their timers and
tasks when it waits, and is woken when a task is posted to one, so
whatever drives the pages (the web view's GUI loop, a content process's
page thread, webbrowse, the tests) drives the workers without knowing
about them. An agent is retired, never freed inside its own task: the
satellite reaper frees it before the next satellite task, and agents of
a network context that goes are freed with it.

Pages and agents are different heaps, so objects cannot pass between
them. **Message links** (`Web.Script.MessageLinks`) carry a message as
the text of its serialization (55-serialization.js) plus the ids of the
link ends it transfers, delivered in order in a task of the receiving
context's loop (`Web.Script.ContextTasks.PostToContext`, which checks
that the context still lives). A MessagePort whose other side is in
another heap is bound to a link end; transferring a same-heap port
moves its place in the entanglement to a relay port whose traffic
crosses a new link. **BroadcastChannel** (`Web.Script.BroadcastChannels`)
is a process-wide hub by origin and name.

**Shared workers** (`Web.Workers.SharedWorkers`): one per origin,
script URL and name; `new SharedWorker` opens a link, keeps one end as
`worker.port` and has the agent fire connect with the other. A blob:
URL's script goes along as text (the blob store is the page's). A
script that cannot be fetched or parsed fires error at every waiting
SharedWorker; the worker goes with the last document that connected to
it, or at close().

**Module workers.** `new Worker(url, { type: "module" })` runs its
script as a module in the worker's realm (`natives.workerEvaluateModule`,
Web.Script.NativeWorkers). Every worker realm has a module resolver
(URL-like specifiers against the importing module's URL; workers have
no import maps) and a fetcher that, in a later window task, asks the
platform (`onWorkerModuleFetch`: fetch(), a JavaScript or JSON MIME
type) and hands the text back in another task, so static imports and
import() load in module and classic workers alike. importScripts throws
a TypeError in a module worker; a graph that fails to load or evaluate
fires error at the Worker. Shared and service workers still run classic
scripts only.

**Caches in workers.** The Cache API is the storage service's
(86-cache-storage.js); a worker agent takes the storage service of the
page that started it (`TScriptEnvironment.SharedStorageBackend`; the
browser's and a content process's shared one otherwise,
`DefaultStorageBackend`), so a service worker and its pages see the same
caches. Opaque responses keep their body away from script (50-fetch.js's
hidden body) so a service worker can hand it on.

**Service workers**: the records (`Web.Workers.ServiceWorkerModel`:
registrations by origin and scope with installing, waiting and active
workers, each with its script and imported scripts; the clients, every
window and frame of the process, with the id their navigation reserved),
the behaviour (`Web.Workers.ServiceWorkers`: one job queue for Register,
Update and Unregister; Install, Try Activate, Activate, Clear
Registration, skipWaiting, clients.claim; running a worker in an agent
when it has an event and ending it after 30 s idle), and the natives
(`Web.Script.NativeServiceWorkers`, with the page side
68-service-workers.js and the worker side 69-service-worker-scope.js).
Every change is pushed as an update (a registration's slots, a worker's
state, updatefound, a client's new controller, a message from a worker)
to the contexts of the origin in order, so each realm's objects change
before the events about them. An update job checks the script in a
fresh agent: it fetches it (Service-Worker: script, no redirects, the
HTTP cache bypassed unless updateViaCache is 'all'), the job checks the
status, a JavaScript MIME type and the max scope (the script's
directory, or Service-Worker-Allowed), compares it with the newest
worker's, and only a changed script is evaluated and installed. A
navigation in a registration's scope that last checked a day ago starts
a soft update.

**Handle Fetch.** The fetcher offers every http and https request that
is not a redirect's and not marked SkipServiceWorker to
`ServiceWorkerFetchHook` (`Web.Fetch.ServiceWorkerHook`) before the
network and before any CORS preflight: a navigation (secure URLs only)
whose URL is in an active registration's scope (the request records the
controller; the navigable gives it and the reserved client id to the new
document's `TFetchClient`, so the page is controlled from its first
script, even when the worker leaves the request to the network), or a
request of a controlled client. If the worker handles fetch, the agent
gets a FetchEvent; respondWith's response comes back as its record and
whole body and is checked against the request (a network error, a cors
response to a same-origin request, an opaque one to a request that is
not no-cors, an opaque redirect, a navigation answered across origins),
then delivered by the fetcher on its own loop; no respondWith continues
with the network, a rejection is a network error. Fetches wait while
the worker is activating. Navigation preload, when enabled, starts a
network fetch with the Service-Worker-Navigation-Preload header for
preloadResponse. Content Security Policy is checked before a request
reaches a worker (main fetch), and a worker's own fetches are checked
against its own policies: those of its script's response, put on its
agent's fetch client and kept with the registration.

**Kept registrations** (`Web.Storage.OriginData`): a registration (scope,
updateViaCache, the waiting or active worker's script, imports and
whether it handles fetch) is kept in a record per origin, loaded when an
origin is first used and saved after each change through
`OriginDataBackend`: the browser's `TFolderOriginData` in
storage/origin-data (a `TMemoryOriginData` while private browsing; the
switch starts the service workers again from the other store), and in
a content process `TContentOriginData`, which asks the browser
(`IpcOriginDataLoad` 343, `IpcOriginDataSave` 344; the network service
refuses origins of other sites than the process's lock). Without a
backend (webbrowse) they live in memory.

Not done: module shared and service workers (type 'module' is refused), push messages and
notifications (no push service; a push event would take the same event
path as message), Background Sync, Clients.openWindow and
WindowClient.focus (they need a notification click: always refused),
WindowClient.navigate resolving to the new client (it resolves null),
dedicated and shared workers as service worker clients, one shared or
service worker across content processes of one site (each process runs
its own, and two processes' registrations of one origin overwrite each
other's records), the update check of imported scripts.

**Tests.** `make web-load-test` (WebLoadTest.Workers; `WebLoadTest
workers` runs only them): two pages sharing a shared worker, a port
through it, a blob: URL, the error, the workers going with the pages;
BroadcastChannel between pages and not across origins; service workers' registration, install and activate with
waitUntil, claim, a made, a cached, a network and a failed response,
messages both ways with a transferred port, matchAll, a navigation
answered by the worker and controlled from its first script, update
with the same and with a new script, skipWaiting, the max scope and
Service-Worker-Allowed, the MIME check, unregister, no service workers
or caches on an insecure page, and a kept registration answering after
everything in memory was forgotten; and a web-platform-tests subset
(wpt-workers.html with a small testharness.js work-alike:
webmessaging/broadcastchannel basics, cache-storage, registration
checks, SharedWorker). `make web-ipc-test` checks the origin data
payloads.

## web-platform-tests on the host (make wpt)

`make wpt` runs the upstream web-platform-tests against the engine on
the Linux host (not part of `make test`; it needs a WPT checkout,
`WPT_ROOT` or `~/Downloads/sources/wpt`, cloned with
`git clone --depth 1 https://github.com/web-platform-tests/wpt`, never
committed). `tools/WptRun` is the runner:

```
wptrun (parent)                                  wpt serve (WPT's own server)
  WptRun.Tests: paths -> tests                     python3 wpt --venv _venv3 --skip-venv-setup serve
  WptRun.Server: starts/stops the server  ------>    --config tools/WptRun/server/config.json
  WptRun.Jobs: N children at once                    --alias_file build/wpt/aliases.txt
     |                                               (127.0.0.1: 8000/8001 http, 8443/8444 https,
     | wptrun --child URL --seconds S --trust-ca    8002 ws, 8445 wss)
     v
  WptRun.Child: one WebBrowse.Session  --- http(s)://web-platform.test:8000|8443/... --->
     console: "wptrun-result:{json}"  <--- testharness.js + our testharnessreport.js
  WptRun.Results / Expectations / Report
```

**The server** is WPT's `wpt serve`, run with the system's Python and
the checkout's vendored modules (tools/third_party): `--venv` names a
virtualenv and `--skip-venv-setup` uses it as it is, so nothing is
installed (the Python handlers need `cryptography`, which the host
has). Our config listens on 127.0.0.1 with `check_subdomains` off: the
test domains resolve only inside our client. The alias file serves
`tools/WptRun/harness/testharnessreport.js` as
`/resources/testharnessreport.js`: it turns off the results table
(`output: false`, as wptrunner does) and, from testharness.js's
completion callback, prints one console line, `wptrun-result:` and
JSON (url, harness status and message, each subtest's name, status and
message). A server already listening on port 8000 is used as it is.
The server runs in a session of its own and is stopped with its
process group when the run ends.

**Host-only client options** (WebBrowse.HostNetwork, never in the
system's build; also on webbrowse as `--map-host DOMAIN=ADDRESS` and
`--trust-ca FILE`): a name and its subdomains connect to a fixed
address without a lookup (`web-platform.test`, `www.`, `www1.`,
`www2.`, the punycode ones, and `not-web-platform.test` all go to
127.0.0.1; /etc/hosts is not touched), and the PEM certificates of a
file are trusted beside the host's roots (WPT's
`tools/certs/cacert.pem`; the TLS server name stays the test domain,
so certificate checks run as for a real site).

**Tests** are found the way WPT's manifest names them (reftests
below): `.html`,
`.htm`, `.xhtml`, `.xht` and `.svg` files that load
`/resources/testharness.js`; `x.any.js` once per global of its
`// META: global=` (window and dedicatedworker by default: `.any.html`,
`.any.worker.html`, and `.any.sharedworker.html`,
`.any.serviceworker.html`, the module variants; ShadowRealm and jsshell
globals are skipped); `x.window.js` and `x.worker.js`; each once per
`variant`. `timeout=long` (META or `<meta name=timeout>`) gives a test
75 s instead of 20 s (testharness.js times out at 10 s or 60 s and
reports what it has); `.https.`, `.h2.` and service worker globals
load over https. Directories named resources, support, tools,
crashtests, reference and print, and -manual, -visual, -crash and
reference files are not tests.

**A child** is the runner's own binary with `--child`: one
`TBrowseSession` (the webbrowse pipeline: TWebPage over libhttp and
libtls on host sockets, layout, scripting, the event loop driven like
the web view) with `EchoConsole` and `FinishMarker` set, so it ends at
the report line rather than at quiet. A child that exits without a
report is a CRASH; one that outlives its time plus 15 s is killed, an
EXTERNAL-TIMEOUT. Tests run `-j N` at once (half the processors, from
sysconf), but never more than half the host's available memory holds
at the child cap: each child limits its own address space
(`WPT_CHILD_MEMORY_MB`, 2048 by default) and CPU time (120 s, behind
the timeouts) first thing (`WptRun.Limits`), since the host has no swap
and a runaway page must fail its test, not the machine.

**Results** are compared with `tools/WptRun/expectations/AREA.txt`
(one file per top-level directory, our own data): per test, the
subtests known to fail and `!harness STATUS` when the harness does not
finish OK; when most of a test's subtests fail, `!passing` and the ones
that pass instead (the shorter list is kept). Only passing or not
counts, so a known failure that turns from FAIL into TIMEOUT stays
known. The run prints each unexpected
failure and each known failure that now passes, a table per directory
(tests passing entirely, subtests passed of all, the rate; a test
without subtests counts as one), and exits 1 on unexpected failures.
`--list` prints every failing subtest with its message, `--update`
rewrites the expectations of the tests run, `--dry-run` lists the
tests. `make wpt` runs `tools/WptRun/curated.txt` (the HTML and
JavaScript API directories); `make wpt WPT_TESTS=dom/nodes
WPT_FLAGS=--list` runs others. Pass rates and the main gaps are kept
in TODO.md.

**Reftests.** A markup file without testharness.js that links to a
reference (`<link rel=match href>` or `rel=mismatch`; not named or
placed as a reference, not a CSS manual test by its `<meta name=flags>`)
is a reftest (`WptRun.Reftests` reads the graph as WPT's manifest does:
the match links first, hrefs resolved against the page,
`<meta name=fuzzy content="[REF:]maxDifference=A-B;totalPixels=C-D">`
allowances with or without the names, `<meta name=viewport-size>`). Its
child is `wptrun --reftest PATH` (`WptRun.ReftestChild`, under the same
caps): each page of the graph is rendered once by a webbrowse session of
its own at 800x600 and scale 1 (`TBrowseOptions.ReftestWait`: after the
load and a quiet page, a bubbling `TestRendered` event at the root, and
the page held while the root's class has `reftest-wait`) into a PNG,
then compared as wptrunner's RefTestImplementation does: a depth-first
walk of the links, a pair passing when the screenshots are equal (the
red, green and blue of every pixel; `WptRun.PixelDifference`) or within
the left page's allowance for that reference, a mismatch when they are
not; a reference with links of its own continues the chain, one without
ends it with a pass, and the test fails when every path fails. The child
prints the harness report with status OK, FAIL (a new harness status,
recorded as `!harness FAIL` in the expectations), ERROR or TIMEOUT, so
results, expectations and the report treat reftests like other tests
(the report has a reftest column). A page has 10 s (30 s for
timeout=long) and the child the pages of its graph times that. The
screenshots of a failing test stay in `build/wpt/reftest-shots/TEST/`
(`--shots DIR` for a second run at the same time); a passing test's are
removed. As wptrunner installs Ahem as a system font, wptrun copies the
checkout's `fonts/Ahem.ttf` to `build/wpt/fonts/ahem/` and its children
use it as a user font directory (`WebUserFontDirectory`, webbrowse
`--user-fonts DIR`).

`tools/WptRun/layout.txt` lists the CSS box model and layout directories
(CSS2 normal-flow, margin-padding-clear, box-display, positioning,
floats, floats-clear, visudet, visuren, linebox, tables, borders,
backgrounds, text, zindex, abspos; css-box, css-sizing, css-display,
css-position, css-flexbox, css-grid, css-tables, css-inline, css-text,
css-values, css-backgrounds, css-overflow; the horizontal tests of
css-writing-modes, since vertical writing modes are not laid out):
`make wpt WPT_TESTS=@tools/WptRun/layout.txt` (15037 tests, about 25
minutes at 8 jobs). Their rates and the work they led to are in TODO.md.

### Validating layout against the test suite and Gecko

The layout work that followed the first reftest run compared failures
with Firefox's source (mozilla-firefox, layout/; read for behaviour
only, nothing copied) where the specifications leave room:

- **Device pixel snapping.** Gecko paints backgrounds, borders and
  clips at rectangles snapped to device pixels (NSRectToSnappedRect,
  WebRender's snapping) and computes border widths as whole device
  pixels (NS_ROUND_BORDER_TO_PIXELS, which libcss's SnapBorderWidth
  already did). Our square backgrounds were snapped but borders and
  rounded boxes were drawn at fractional edges, so a box below a line of
  normal line-height (y 50.4) bled anti-aliased edges: borders and
  rounded backgrounds now snap their border box like square ones.
- **XHTML.** Gecko parses application/xhtml+xml with its XML parser;
  ours went through the HTML parser, so the CDATA sections of about
  2000 CSS2 style sheets were text in the sheet and the UTF-8 text
  decoded as windows-1252. `Web.Xml.Parser` now keeps its open elements
  on a stack and pauses after a script element's end tag
  (`TXmlDocumentParser.OnScriptEnd`, HTML's "pause" for a pending
  parsing-blocking script); the loader resumes it when the script has
  run (`TScriptScheduler.XmlScriptEndTagReached`), so inline scripts see
  the tree so far and external ones block as in HTML. A prefixed SVG
  element (`svg:svg`) is SVG (`TElement.IsSvg` looks at the namespace of
  the namespace-and-prefix id).
- **The initial containing block.** As in Gecko's viewport and canvas
  frames, absolutely positioned boxes without a positioned ancestor are
  placed in the viewport-sized rectangle at the canvas origin, not the
  root element's box.
- **Tables** (nsTableFrame, FixedTableLayoutStrategy, the BC border
  code): misparented table parts get anonymous tables (CSS 2.2 17.2.1,
  as nsCSSFrameConstructor's pseudo-frame creation does); the fixed
  table layout takes column widths from the column elements and the
  first row's cells only (lengths, percentages with padding and border,
  spans shared out, percentage columns giving back when too wide, the
  rest to auto columns, else to length columns, else to percentage
  ones), and applies only when the table's width is not auto
  (nsTableFrame::IsAutoLayout); `border-collapse: collapse` resolves
  one border per grid edge segment (hidden, none, width, style, cell >
  row > row group > column > column group > table, earlier wins),
  splits each across its line as Gecko does (the larger half above and
  left: BC_BORDER_START_HALF / END_HALF), gives cells and the table
  those halves as used borders (no table padding) and paints the edges
  from the table over its cells' backgrounds
  (`Web.Layout.TableBorders`, `Web.Paint.Builder`'s
  PaintCollapsedBorders). Absolutely positioned table parts reach their
  containing block.
- **Floats** (BlockReflowState's float avoidance): a box with a
  formatting context of its own must fit beside the floats over its
  whole height; where its margin box does not, it moves down past the
  next float bottom and tries again.
- **aspect-ratio** (nsIFrame::ComputeSize's ratio transfer): an auto
  height from the width (definite for percentages inside, never less
  than the content with min-height auto and visible overflow), an auto
  width from a definite height, absolutely positioned boxes included.

## IndexedDB, the Cache API and navigator.storage

Pages keep structured data in **IndexedDB** (Indexed Database API 3.0),
responses in the **Cache API**, and ask **navigator.storage** how much
they use; all three live on one **storage service**
(`Web.IndexedDb.Service`), which has no DOM and no script engine:

```
page (platform/80-86*.js)                 storage service (Web.IndexedDb.*)
  IDB* objects, scheduling, events          origins: databases, stores, records, indexes
  key paths, index keys, clones      bytes  connections, transactions (undo logs), quota
  natives.idbExecute(request) ------------> Execute(client, origin, request): reply
  natives.onIndexedDbNotice   <------------ Notice (versionchange, closed, blocked)
     |                                         ^
     | content process: WebContent.IndexedDb   | browser: WebView.NetworkService
     +---- IpcIndexedDbRequest 340 ----------->|  (refuses other sites' origins)
     +---- IpcIndexedDbClientClosed 341 ------>|
     <---- IpcIndexedDbNotice 342 -------------+
```

**Where it runs.** In the browser the service is WebView.Network's
`SharedIndexedDb` (in the storage folder's `indexeddb` folder, the
browser's ~/.settings/browser/storage/indexeddb; while private browsing
a second one in memory, emptied when private browsing ends) and content
processes reach it only through the network service: a renderer has no
files. A content process's `TContentIndexedDbBackend` sends each request
with its script context's client id and the origin the page environment
computed, and waits for the reply (`TContentConnection.Call`); the
network service checks the origin against the site the process is
locked to (`[network] refused IndexedDB of ...` otherwise) and keeps a
`TRemoteDatabaseClient` per client id, whose notices go back as
IpcIndexedDbNotice. A web view without separate processes, webbrowse
and the tests use a service in the program (the web view the shared
one, a page without a host one in memory of its own). Clearing local
storage (`ClearWebStorage`) clears it too. The renderer's request is
only bytes the service parses (`Web.IndexedDb.Wire`: a reader never
reads past its data; a malformed request is refused), and every
connection and transaction belongs to the client that made it: naming
another's is refused.

**The service.** An origin's databases (namespace 0, what pages open;
namespace 1, the Cache API's own "caches" database, which pages cannot
name) are loaded from one file per origin the first time the origin is
used (`Web.IndexedDb.Files`: a signature, then every database whole;
written to a temporary file that replaces the old one). A store's
records and an index's entries are sorted byte strings
(`Web.IndexedDb.Entries`): keys are encoded so that their bytes sort as
IndexedDB orders keys (`Web.IndexedDb.Keys`: numbers, then dates,
strings by UTF-16 code unit, binary, arrays; no encoding is the
beginning of another), so an index entry is the index key followed by
the primary key and every bound, "next", "next unique" or "previous
unique" is a binary search for "at or above" a key or its prefix
successor (`Web.IndexedDb.Operations`). An index also keeps its pairs
the other way round, so overwriting or deleting a record finds its
entries. The page computes index keys (only it can evaluate key paths
on values); the service checks unique indexes, add's no-overwrite and
the quota before it changes anything, and bumps the key generator past
explicit numeric keys. Every change goes to the transaction's undo log
(`Web.IndexedDb.Database`): list changes through the lists' observer,
schema changes (stores and indexes made, deleted, renamed, the version,
generators) explicitly; abort plays it backwards, and an aborted
upgrade of a database it made removes the database. The service
schedules between clients: a transaction starts when no running one of
the same database overlaps it with either readwrite (an upgrade holds
the whole database); otherwise the page is told to wait and asks again.
Opening at a higher version or deleting while other connections are
open sends each a versionchange notice and then the requester a blocked
notice (in that order, so its blocked event comes after their
versionchange events); the page asks again until they have closed. An
origin is written (by `SaveAll`: the browser's IPC thread every 5 s
with local storage, a page environment's service a second after a
request, and at the end) only when it changed and no transaction of it
has uncommitted changes. Quota: 512 MiB of keys and values per origin
(`QuotaBytes`; QuotaExceededError past it); `persist()` marks the
origin persistent in its file (nothing is evicted yet).

**The page's side.** The platform scripts implement the API's
semantics in the window's realm. Values are cloned when stored
(`80-structured-serialize.js`: primitives with lone surrogates, Boolean,
Number, BigInt and String objects, Date, RegExp, ArrayBuffer and
resizable ones, typed arrays and DataView sharing their buffer, Map,
Set, arrays with holes and extra properties, plain objects, the native
errors, DOMException, Blob and File with their bytes, cycles; anything
else is a DataCloneError thrown at once), keys and index keys are
computed from the clone, and a generated key is asked of the service
and injected before the value is serialized again. A transaction asks
the service to start once no earlier unfinished transaction of the
window overlaps it; a started transaction runs each request's operation
at once, in order, and queues a task per request (`natives.queueTask`: a
task of the page's event loop, never clamped like nested timers) that
fires success or error; while it fires the transaction is active, and it
stays active through the microtasks after it until the end of that
microtask checkpoint (`TBindingContext.RequestCheckpointCleanup`, the
standard's "cleanup Indexed Database transactions"), so promise wrappers
(idb, Dexie) can chain requests. An inactive transaction with nothing
left to deliver commits; commit() ends one early. Error events bubble
from the request to the transaction and the database
(`natives.setEventParent`: `TStandaloneEventTarget.EventParent`); one
not canceled aborts the transaction, and so does a handler that threw
(`natives.reportedErrors`). Abort reverts the service's changes and the
upgrade's schema and version on the page's side, gives the requests not
delivered yet AbortError error events, then fires abort. Cursors keep
their position (key and primary key) and ask the service for the next
record each step (`Seek`: direction, position, target key and primary
key, count), so they see changes made while they iterate.

The **Cache API** (secure contexts) keeps caches in namespace 1: a store
of names with the order they were made in and a store of entries
(generated keys keep the order they were put in) indexed by cache name
and by cache name and URL without fragment; each operation is one
transaction of the service (asked again while the service says wait),
matching is "query cache" (ignoreSearch, ignoreMethod, ignoreVary, Vary,
a fragment never counts), and stored responses come back through
`internal.makeStoredResponse` (50-fetch.js). Service workers, when they
come, use the same caches. **StorageManager** (secure contexts) asks
the service for the origin's usage and quota and for its persistence.
Dedicated workers get the window's indexedDB, caches and the interfaces
(their origin is the window's).

**Natives and hooks.** `Web.Script.NativeStorage` gives `idbAccess`,
`idbExecute`, `queueTask`, `requestCheckpointCleanup`,
`reportedErrors` and `setEventParent`; the environment hooks are
`IndexedDbAccess` (none, allowed, denied for an opaque origin),
`IndexedDbExecute` and `QueueScriptTask`. `TPageScriptEnvironment`
implements them with `Web.Script.PageStorage` (a client per script
context, closed when the context goes; notices posted to the page's
event loop from any thread) over its `IndexedDb` backend
(`TWebEngineView.IndexedDb`, else `SharedIndexedDb`).

**Web Locks** (`platform/88-web-locks.js`, `Web.Locks`). navigator.locks
(LockManager: request, query; Lock) rides on the same service, so an
origin's locks are shared by all its processes: the requests are ops
26 to 29 (request, release, abort, query) and the grants and steals are
notices 4 and 5 (`IdbNoticeLockGranted`, `IdbNoticeLockStolen`).
`TLockManager` keeps the held locks and a queue per origin and name:
a request is granted when it is first in its name's queue and nothing
held conflicts (exclusive: nothing held; shared: no exclusive held);
ifAvailable that cannot be granted at once answers "not available"
(the callback gets null); steal releases the name's held locks (their
requests reject with AbortError) and goes first. A lock belongs to
the script context's client: `ClientClosed` (the context went, or its
process died: the network service closes a dead connection's clients)
releases its locks and drops its waiting requests, which may grant
others. The page's side makes the callback's promise settle the
request's and releases the lock when it does; a signal aborts a
waiting request (AbortError, or the signal's reason). A dedicated
worker shares its window's navigator, so its locks are the window's;
shared and service workers have their own clients.

**Tests.** `make web-script-test`: `indexeddb.js` (upgrades, stores,
indexes, cursors, events and their order, abort, versionchange and
blocked, deleteDatabase, databases), `indexeddb-values.js` (every
serializable type, DataCloneError, the order of every key type),
`indexeddb-cursors.js` (directions, advance, continue to a key,
continuePrimaryKey, getAll with a count, update and delete while
iterating), `indexeddb-lifetime.js` (promise chains in a transaction,
commit(), a throwing handler, scheduling of overlapping transactions,
an upgrade aborted by a unique index over duplicates, two connections),
`cache-storage.js` (put, match, matchAll, keys, delete, Vary,
ignoreSearch, caches.keys order, estimate, persist), `web-locks.js`
(grant order, shared and exclusive, ifAvailable, abort, steal, query,
the option checks); these follow
web-platform-tests' IndexedDB and cache-storage cases. `make web-test`
(`WebTest.IndexedDb`: key order, entry lists, an origin's file read back
by a new service with committed changes only, abort, an aborted upgrade,
refused requests, clearing). `make web-ipc-test`: the payloads of 340 to
342, cut short at every length.

**Not yet.** The service keeps each open origin's databases in memory
and writes an origin's whole file; storage is never evicted; the
persistent-storage permission does not follow persist(); IndexedDB's
getAllRecords() (editor's draft); the origin
private file system (navigator.storage.getDirectory) is not there.
