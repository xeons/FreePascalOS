# Web engine (libweb): DOM, loading and scripts

<!-- summary: Atoms, encodings, the DOM, the HTML parser, event loop, fetching, navigation, script bindings -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Web engine (libweb)

libweb (`userland/lib/web`, `libweb.so`, units `Web.*`) is the browser
engine that both the browser application and the web view control will
use: the WHATWG Encoding Standard, the HTML parser and the DOM; the
event loop, fetching through libhttp (the Fetch Standard's rules),
loading documents and their subresources, and navigation with session
history; styling through libcss, text through libfont, layout and
painting through libdrawing and libimage (sections below). The script
bindings put the DOM in front of libjavascript. `htmldump` and
`webrender` (in /bin) are its command line front ends.

### Atoms and namespaces

Names are atoms (`Web.Atoms`): a process-wide table interns element and
attribute local names, namespaces, prefixes, event types and class
names once, and they compare as 32 bit integers. The well-known HTML,
SVG and MathML names are predeclared constants (`AtomDiv`,
`AtomForeignObject`, `AtomSvgNamespace`, ...), generated at build time
from `data/well-known-names.txt` by `make-tables.py`; the table only
grows and is not locked (the documents' thread makes atoms). A node
keeps its namespace and prefix together as a 16 bit `TNamespaceId`
(`Web.Namespaces`), an index into a table of (namespace, prefix) pairs
whose common ones are fixed (`NamespaceHtml`, `NamespaceSvg`,
`NamespaceXLink` with the xlink prefix, ...).

### Encodings

`Web.Encoding.*` implements the Encoding Standard: all encodings and
their labels (from `data/encoding-labels.txt`), "get an encoding",
streaming decoders that take bytes in any number of pieces and append
UTF-8 to a `TTextBuffer` (UTF-8 with the standard's maximal-subpart
replacement, UTF-16LE/BE with lone surrogates replaced, the 27
single-byte encodings from index tables in `data/single-byte-indexes.txt`,
x-user-defined, replacement), the BOM sniff, the meta prescan with its
"get an attribute" algorithm, the extraction of a charset from a
Content-Type pragma, and the HTML encoding sniffing algorithm (BOM,
transport charset: certain; prescan of the first 1024 bytes: tentative;
windows-1252). The UTF-8 encoder (lone surrogates to U+FFFD) and UTF-16
helpers are in `Web.Encoding.Utf8`.

**Multi-byte encodings.** The CJK decoders follow the standard's
handlers byte by byte: `Web.Encoding.ChineseDecoders` (gb18030, which
GBK decodes with too, with the four-byte ranges; Big5 with its four
two-code-point pointers), `Web.Encoding.JapaneseDecoders` (EUC-JP with
JIS X 0212, Shift_JIS with the user-defined area, ISO-2022-JP's escape
states) and `Web.Encoding.KoreanDecoder` (EUC-KR). Their frame,
`Web.Encoding.MultiByteDecoder`, keeps the bytes a handler "restores"
in a small queue taken before the input, so a sequence split between
pieces decodes as a whole one does, and passes ASCII runs straight
through while no sequence is open.

**Encoders.** `Web.Encoding.Encoders` takes text (UTF-8) to an
encoding's bytes one scalar value at a time (UTF-8, the single-byte
encodings, x-user-defined; the CJK ones in
`Web.Encoding.MultiByteEncoders`, with ISO-2022-JP's escapes and the
standard's index Shift_JIS and index Big5 pointer rules), with the two
error modes on top: `EncodeText` ("html": `&#N;`) and
`PercentEncodeAfterEncoding` (the URL Standard's, `%26%23N%3B`). The
"index pointer" lookups use reverse tables (`Web.Encoding.MultiByteIndexes`)
sorted the first time an encoder needs one. libhttp's URL parser takes a
query encoder (`TUrlQueryEncoder`); `QueryEncoderFor` gives one for a
document's character set, which `ResolveUrl` and the loading context
pass, so the query of a URL in a Shift_JIS page is Shift_JIS
("encoding-parsing a URL").

The data files were written once from the standards' tables (the named
references and the single-byte indexes with Python's own copies of
them, patched where WHATWG differs: KOI8-U is KOI8-RU, windows-1255
0xCA, the C1 bytes of the windows-* encodings). The multi-byte indexes
(`data/multi-byte-indexes.txt`, jis0208, jis0212, EUC-KR, gb18030 with
its ranges, Big5, the ISO-2022-JP katakana) are a compact copy (runs of
consecutive code points folded) that `scripts/encoding-indexes.py`
writes from the WHATWG's indexes.json, downloaded into
~/Downloads/sources/encoding-indexes; make-tables.py turns them into
`Web.Encoding.MultiByteTables.inc` at build time.

### Text: UTF-8 inside, UTF-16 at the API

The DOM keeps text and attribute values in UTF-8 (`string`). The DOM's
offsets and lengths (`length`, `substringData`, `splitText`, later
ranges and JavaScript's view of strings) are in UTF-16 code units;
`TCharacterData` converts them with `Web.Encoding.Utf8`, and a text node
remembers whether its text is all ASCII (a flag computed on first use),
in which case offsets are the same and no scan is needed. A lone
surrogate set from JavaScript is kept as generalized UTF-8 (WTF-8, the
surrogate's three bytes); the parser never makes one. The tokenizer can
work on bytes because every character HTML's syntax looks at is ASCII:
non-ASCII bytes only ever pass through as data.

### The DOM

`Web.Dom` holds the node classes (they refer to each other, so one unit,
its code spread over `Web.Dom.*.inc` by concern): `TNode`,
`TContainerNode` (documents, fragments, elements: only these have child
links), `TCharacterData` with `TText`, `TCDataSection`, `TComment`,
`TProcessingInstruction`, `TDocumentType`, `TElement`, `TAttr`,
`TDocumentFragment` and `TDocument`; `TNodeList` (live child lists that
remember their position, fixed lists), `THtmlCollection` (live, cached
until the global DOM version moves: `children`, `getElementsByTagName`,
`...TagNameNS`, `...ClassName`, `namedItem`), `TDomTokenList`
(`classList`), `TNamedNodeMap`. `Web.Dom.Exceptions` has DOMException
(`EDomException` with the WebIDL error name and legacy code).

- The mutation algorithms follow the DOM Standard: ensure pre-insertion
  validity, pre-insert, insert (fragments insert their children),
  append, replace, replace all, pre-remove, remove and adopt, and the
  Node, ParentNode and ChildNode methods on them (`insertBefore`,
  `replaceChildren`, `before`, `replaceWith`, ...), with
  HierarchyRequestError and NotFoundError where the standard throws.
  Element and attribute names are checked with the relaxed 2025 rules
  ("valid element local name"), and `createElementNS`/`setAttributeNS`
  use "validate and extract". Live ranges and node iterators are marked
  in the code for the Range work of a later phase.
- Attributes are an array of 16 byte records (value, local name atom,
  namespace id) on the element; `Attr` nodes are made only when asked
  for and keep their identity while the attribute lives. Ids are in a
  per-document map (each id's connected elements, the first in tree
  order found when several share it and kept until they change); class
  names are cached as atoms for selector matching (`HasClass`).
- `TDocumentObserver` is the hook for later phases: it gets exactly the
  tree mutation records MutationObserver queues (`TreeMutated`), the
  children changed steps, each node becoming connected (after the
  insertion, like the insertion steps scripts need) or disconnected,
  attribute and character data changes with old values.
  `TDocument.ElementClassFor` picks the element class (the bindings pick
  an element's interface from a table by local name instead, so all
  elements stay TElement); `LayoutData` and `ScriptWrapper` are slots for
  layout and the bindings; `DefaultView` is the window, the document's
  parent in event paths (but for load events).
- Templates have their contents in a fragment of the document's
  inert "template contents owner" document; cloning copies them and
  adoption moves them, as the HTML Standard says.

Events (`Web.Dom.Events`): `TEventTarget` (no fields of its own; nodes
keep their listeners in the rare data), `TEvent`, `TEventListener`
objects owned by the target's list. Dispatch builds the path through
"get the parent", runs capture listeners from the top down, the
target's capture and then other listeners, and bubble listeners back
up; stopPropagation, stopImmediatePropagation, preventDefault
(cancelable only, not in passive listeners), once, listeners added or
removed during dispatch, and exceptions in listeners (reported, the
others still run) behave as the standard says. The path is a list of
structs (invocation target, shadow-adjusted target, related target,
the closed tree marks), so events cross shadow trees as the standard
says: listeners see the target and related target retargeted against
their own tree, a shadow root passes an event to its host only when it
is composed or did not start in that tree, a slotted node's parent is
its slot, targets that would show a shadow tree are cleared after
dispatch, and composedPath() leaves out the closed trees the current
target is outside of (`TEventTarget`'s virtual node hooks: root, host,
closed, assigned slot).

**Shadow trees** (`Web.Dom.Shadow.inc`, `Web.Dom.Slots.inc`). A
`TShadowRoot` is a document fragment whose host is its shadow host
(attachShadow's checks: HTML elements of the valid host names and valid
custom element names; open or closed, delegatesFocus, slotAssignment
named or manual, clonable, serializable; a declarative root of the same
mode is emptied and reused). The host owns it, and for references its
parent is the host, so script holding a node of a shadow tree keeps the
host alive. Shadow-including tree order (an element, its shadow tree,
its children) drives connecting and disconnecting: the nodes of a
connected host's tree are connected, get NodeConnected, run their
scripts and load their images, but their ids are not the document's
(ShadowRoot.getElementById walks its tree). Slots: named assignment
(a host child's slot attribute against the first slot of that name in
tree order) and manual (HTMLSlotElement.assign), "assign slottables
(for a tree)", "assign a slot", flattened assigned nodes; the
insertion, removal and attribute change steps call them only for
documents that ever had a shadow root, and only scan a shadow tree that
ever had a slot. A changed assignment signals a slot change (slotchange
at the next mutation observer microtask, after the observers'
callbacks) and tells the observers (`SlotAssignmentChanged`); pointers
between slots and slottables are weak both ways. `FlatTreeParent`,
`FlatTreeFirstChild` and `FlatTreeNextChild` walk the flat tree (a
host's children are its shadow tree's, a filled slot's its assigned
nodes, an empty slot's its own), which styling and boxes follow.
Cloning copies a clonable shadow root (even for a shallow clone); the
serializer writes serializable ones as declarative templates for
getHTML({serializableShadowRoots}).

### Node size and lifetime

A node object is small: after the VMT, 8 bytes hold its kind, flags,
namespace id and local name atom; then the parent and sibling links,
its document, a layout data slot and a pointer to rare data (script
wrapper, reference counts, listeners, cached lists, Attr objects,
template contents), made only when needed. On x86-64 an element is 88
bytes (96 with the heap's header; the size was chosen to fit that heap
class) and a text node 72 (80). On the test's generated document
(3.4 MB of HTML, 380,000 nodes) the whole document costs about 150
bytes of heap per node, text and attributes included; whitespace-only
texts between tags are shared strings.

Nodes are kept alive by their parent and by references (Retain/Release:
the bindings will hold one per wrapper). A node counts the references
in its whole subtree, so a detached subtree knows at once whether
anything in it is referenced; a referenced detached subtree keeps its
document alive; a document lives while referenced (its creator holds
the first reference) or while anything of it is. Detached unreferenced
subtrees (removed nodes, nodes created and never inserted) are listed
and freed by `CollectGarbage`, which the owner calls between tasks,
never in the middle of an algorithm, so a removed node stays valid
until then; a document frees its listed nodes when it goes. Trees are
freed, cloned, compared and serialized without recursion, so a parsed
tree may be any depth.

A node may have pending activity (`TNode.BeginPendingActivity`, paired
with `EndPendingActivity`): it is retained, and the bindings' root
provider marks its script wrapper, so the wrapper's listeners live even
outside the document until what the node waits for has happened. An
image loading outside the document (`new Image()`) holds it from the
start of its fetch until its load or error event has fired.

### The HTML parser

`Web.Html.*` is the HTML Standard's parsing algorithm, complete:

- The input stream (`Web.Html.InputStream`) keeps decoded text with CR
  and CR LF normalized (also across pieces) and counts the input
  stream preprocessing errors.
- The tokenizer (`Web.Html.Tokenizer`, states in
  `Web.Html.Tokenizer*.inc`) has every state of the standard, with the
  parse errors by their codes. It stops wherever the input runs out and
  carries on with the next piece; lookaheads ("DOCTYPE", "[CDATA[",
  named references) wait until enough input is there. Plain runs of
  text are copied in one move and reach the tree builder as one token.
  The 2231 named character references (`data/named-character-references.txt`)
  are matched longest first by narrowing the sorted names one character
  at a time.
- The tree builder (`Web.Html.TreeBuilder`, modes in
  `Web.Html.TreeBuilder*.inc`) has all 23 insertion modes, the stack of
  open elements with the scope checks, the list of active formatting
  elements with the Noah's Ark clause, the adoption agency algorithm,
  foster parenting, template contents and the template insertion modes,
  foreign content with the SVG and MathML name and attribute adjustments
  and integration points, the document mode from the DOCTYPE
  (`Web.Html.Quirks`), and the fragment case. Parse errors are counted
  (and listed with `CollectErrors`), never fatal.
- `Web.Html.Parser` joins them: bytes in, with sniffing and decoders; a
  meta charset met later while the confidence is tentative switches the
  decoder when everything so far was ASCII and otherwise asks for a
  restart, which `ParseHtmlDocument` does. For scripts (phase 2) the
  parser calls a `TScriptHost` at each script end tag with the insertion
  point set and the script nesting level raised; the host can call
  `DocumentWrite`, which tokenizes the written text at once up to the
  insertion point, and can pause the parser for a parsing-blocking
  script (`Resume` carries on). With scripting off (the default)
  noscript is parsed as markup. `ParseHtmlFragment` is the fragment
  parsing algorithm.
- `Web.Html.Serializer` is the HTML fragment serialization algorithm
  (attribute values escape `<` and `>` too, as since 2025),
  `Web.Html.Markup` innerHTML, outerHTML and insertAdjacentHTML, and
  `Web.Html.TreeDump` the html5lib test format.

Declarative shadow roots: a `<template shadowrootmode>` start tag
attaches a shadow root (clonable, serializable and delegatesFocus from
its attributes) to the adjusted current node and stands for it on the
stack, never inserted, so the template's content parses into the
shadow root; documents and setHTMLUnsafe allow them, innerHTML and
DOMParser do not. With custom element definitions (and outside
fragments) the parser constructs a defined custom element at once and
runs the reactions after each insertion ("create an element for a
token" with will execute script).

**Form owners.** The parser associates a form-associated element with
the form its form element pointer names when that form is not an
ancestor (`<table><form><tr><td><input>`), as a weak link in the
control's state (`Web.Dom.FormControls.AssociateParserForm`).
`FormOwner` is HTML's "reset the form owner": the form attribute's form
(or none), the nearest form ancestor, else that parser form while both
share a tree; form.elements walks the form's whole tree.

Not yet: the 2025 customizable `<select>` parser changes (the classic
"in select" modes are implemented).

### The event loop

`Web.EventLoop` is a page's event loop (HTML 8.1.7), single threaded:
everything of its documents runs on the thread that drives it.

- Task queues per task source (`Web.EventLoop.Tasks`: user interaction,
  DOM manipulation, networking, navigation, history traversal, timer,
  posted message, rendering). A turn takes the user interaction queue's
  first task if there is one, otherwise the oldest task of all queues,
  then does a microtask checkpoint. A task has a group (its document,
  window or loader); `DiscardTasks` drops a group's tasks when it goes.
- The microtask queue; the JavaScript engine's jobs go in as
  microtasks, and `OnMicrotaskCheckpoint` runs after each emptied queue.
- Delayed tasks (`Web.EventLoop.DelayedTasks`): a binary heap by due
  time and then by the order set; cancelling by handle leaves the slot
  to be skipped, and the heap is compacted when cancelled slots
  outnumber live ones.
- Timers (`Web.EventLoop.Timers`): setTimeout, setInterval and clear*
  for a global, with the standard's timer nesting level: above 5 a
  timeout below 4 ms becomes 4 ms; an interval schedules itself from
  its own task, so it clamps from its sixth run on; a timer cleared
  after its task was queued does nothing. Handlers are `TTimerHandler`
  objects (the bindings will wrap functions and strings).
- `requestAnimationFrame` (`Web.EventLoop.AnimationFrames`): the
  callbacks present when a frame starts run, each followed by a
  microtask checkpoint; ones requested meanwhile wait for the next
  frame, cancelled ones do not run.
- Rendering opportunities: the web view calls `RenderingOpportunity`
  when it can paint; each `TRenderingClient` (a window) runs its frame
  callbacks and then its `OnUpdateRendering` (layout and paint).
  `RequestRendering` asks for a frame (`OnRenderingRequested`).
- Other threads (network completions, image decoders) hand work over
  with `PostTask`, which is locked: tasks wait in an inbox, and
  `OnWake` (called on the posting thread) lets a GUI thread post itself
  a message; `WaitForWork` blocks a dedicated page thread until a task
  comes or a timer is due. The clock can be replaced (tests drive time
  by hand).

`Web.IdMaps` is the id to object hash map they use (the system's
runtime has fgl, not Generics.Collections).

### Fetching

`Web.Fetch.*` is the document side of the Fetch Standard over libhttp,
decided on the page thread:

| Unit | What it is |
|---|---|
| `Web.Fetch.Requests` | `TFetchRequest` (method, URL, fields, body, destination, mode, credentials, redirect and cache modes, referrer and policy, initiator, parser metadata, fetchpriority and the RFC 9218 priority, URL list, tainting) and `TFetchClient` (a document's URL, origin, referrer policy, CSP list, secure context, top-level origin) |
| `Web.Fetch.Responses` | `TFetchResponse`: type (basic, cors, opaque, opaqueredirect, error), status, fields, URL list, MIME type and the sniffed one |
| `Web.Fetch.Fetcher` | main fetch, scheme fetch, HTTP fetch, redirects, sniffing before delivery |
| `Web.Fetch.HttpHops` | one exchange on a libhttp fetch task thread; its head, data and outcome posted back as networking tasks; at most 12 run at once, the others wait (documents, style sheets, scripts and fonts ahead of images); a hop whose thread cannot be made fails like a network error |
| `Web.Fetch.Monitors` | `TFetchMonitor`: told of each fetch's start, response, failure, end or cancel (a network log; webbrowse -n) |
| `Web.Fetch.Jobs` | a fetch in progress and its consumer (`ProcessResponse`, `ProcessBody`, `ProcessEndOfBody`, always in later tasks). The two know each other: a consumer that is freed, even from inside one of its own calls, cancels its running jobs and detaches all of them (nothing more reaches it); a job that is freed tells its consumer (`JobReleased`) so a kept job pointer is cleared; `TFetchJob.Cancel` stops a job without the fetcher at hand |
| `Web.Fetch.NetworkContexts` | a profile's libhttp client (connections, cookies, cache), HSTS store, preflight cache, Accept-Language; shared by its pages |
| `Web.Fetch.MimeTypes` | MIME Sniffing's parser and serializer, Fetch's "extract a MIME type", the type groups |
| `Web.Fetch.Sniffing` | the MIME type sniffing algorithm, the image context, the Apache bug |
| `Web.Fetch.DataUrls` | data: URLs with forgiving-base64 |
| `Web.Fetch.ReferrerPolicy` | the policies, parsing, stripping, "determine request's referrer", potentially trustworthy URLs |
| `Web.Fetch.Cors` | safelisted methods and headers, preflight decisions and checks, the CORS check, exposed headers, the preflight cache |
| `Web.Fetch.MixedContent` | upgrades (images, audio, video; everything under upgrade-insecure-requests) and blocking |
| `Web.Fetch.Hsts` | RFC 6797: the field, known hosts with includeSubDomains, upgrades, saving to text |
| `Web.Fetch.ContentSecurityPolicy` | CSP 3 policies parsed and stored (field, report-only, meta); `TCspViolation` and the client's `TCspViolationReporter` |
| `Web.Fetch.CspSources` | CSP 3 source lists: '*', scheme and host sources (wildcards, ports, paths, ignored after a redirect), 'self', scheme-part matching (http: covers https:, ws: covers wss:/http:/https:), keywords, nonces, hashes (SHA-256/384/512, base64 or base64url), integrity metadata against hash sources |
| `Web.Fetch.CspChecks` | the checks: requests (the destination's effective directive through its fallback list; scripts and workers by nonce, integrity, 'strict-dynamic' or URL), inline script/style/attributes, eval, form-action, base-uri; each violated policy reported, enforced ones block |
| `Web.Fetch.WebSockets` | a page's WebSocket connections: libhttp's in this process or the transport's (the browser's network service); their events copied into networking tasks |
| `Web.Fetch.LocalFiles` | file: URL paths, MIME types by extension, folder index pages |

Main fetch computes the Referer (the request's policy, else the
client's, else strict-origin-when-cross-origin), applies
upgrade-insecure-requests and the mixed content upgrade, HSTS, then
blocks the insecure requests left on a secure page (top-level
navigations excepted). By scheme: about:blank (an empty UTF-8 HTML
document), data:, file: (only from a file: document or the browser
itself, read in 64 KiB pieces, folders as an index page), http and
https. By mode: same-origin requests to another origin fail; no-cors
ones get an opaque response, which the engine still reads inside
(images, style sheets) though scripts never will; cors ones need the
CORS check and, for unsafe methods or headers, a preflight (OPTIONS
with Access-Control-Request-Method/-Headers, the answer checked and
cached per origin, URL and credentials for Access-Control-Max-Age, at
most 7200 s). HTTP fetch adds Accept by destination, Accept-Language,
Origin (CORS requests and other unsafe methods), Sec-Fetch-Dest, -Mode,
-Site and -User on trustworthy URLs, cookies and authentication as the
credentials mode says for that hop, the SameSite context for libhttp's
jar (top-level navigation, same site as the top-level document, user
initiated), and the cache mode. libhttp follows no redirect: each one
is decided here (at most 20, http and https only, no credentials in a
CORS request's location, the CORS check of a redirect and the origin
becoming opaque after a cross-origin one, RFC 9110's method changes, a
Referrer-Policy on the redirect applied) and the new URL goes through
main fetch again. A response's Strict-Transport-Security is taken
(https, domain names only), X-Content-Type-Options: nosniff blocks
scripts and style sheets of the wrong type, the MIME type is extracted,
and when the request asks (navigations, images) the first 1445 bytes
are sniffed before the consumer sees the response - only when sniffing
can change the type (none or unknown, the Apache defaults, images), so
a typed HTML page streams from its first byte.

**Content Security Policy** (CSP Level 3). A document's policies come
from its response (Content-Security-Policy, -Report-Only; meta
policies as the parser meets them, enforced only), and a local-scheme
document (about:blank, srcdoc, data:, blob:) copies its creator's. The
fetch client holds the list; the document points at it
(`TDocument.SecurityPolicy`) so the style and binding layers can check
too. What is enforced:

| Where | Directive | How |
|---|---|---|
| main fetch, again after every redirect | the destination's: connect-src (fetch, XHR, EventSource, beacons, WebSocket), script-src-elem, style-src-elem, img-src, font-src, media-src, frame-src (an iframe's navigation, against its embedder's policy: `TFetchRequest.PolicyClient`), worker-src, object-src, manifest-src, each with its fallback list | scripts: a nonce (the element's), integrity hashes, 'strict-dynamic' (not parser-inserted), else the URL |
| script preparation | script-src-elem | inline scripts: 'unsafe-inline' (ignored beside a nonce, a hash or 'strict-dynamic'), the nonce, a hash |
| style blocks, style attributes | style-src-elem, style-src-attr | a refused `<style>` has no sheet; a refused attribute does not apply (what element.style writes is exempt) |
| event handler attributes | script-src-attr | hashes only with 'unsafe-hashes' |
| eval, Function, string timers | script-src | 'unsafe-eval'; libjavascript asks `TJsRealm.CompileStringsCheck` (HostEnsureCanCompileStrings) and throws EvalError |
| form submission, `<base href>` | form-action, base-uri | no fallback |
| frames' responses | frame-ancestors | (Web.Navigation.FramePolicy) |

A violation (`TCspViolation`) goes to the document's reporter
(`Web.Loading.CspReports`), which in a DOM manipulation task fires a
`securitypolicyviolation` event (SecurityPolicyViolationEvent, bubbling
and composed) at the element or the document, and posts a report: to
the report-to group's endpoint from Reporting-Endpoints
(application/reports+json, a csp-violation report) or else to each
report-uri (application/csp-report). Reports have no client (they
outlive the document), the document's origin, no referrer, and are
sent once per directive, policy and blocked URL (at most 100). The
preload scanner does not speculate under a policy (its guesses would
lack nonces).

Nonces: an element's [[CryptographicNonce]] slot
(`TElement.CryptographicNonce`, in its rare data once it differs from
the attribute) is what the checks and element.nonce use. Under a
header-delivered policy (`TCspList.HasHeaderDelivered`) the loading
observer hides the nonce of each HTML and SVG element as it is
connected: the attribute becomes empty and the slot keeps the value
(`HideNonce`); a changed attribute sets the slot, cloning copies it.
A module script's imports, static and dynamic, are fetched with its
root's nonce (`TContextModules` keeps each module's, the nonce passed to
`TScriptScheduler.FetchScript`), so a nonce-only script-src allows the
graph.

Not done: the sandbox directive, Trusted Types
(require-trusted-types-for), workers' own policies.

**Synchronous XMLHttpRequest** (XHR 3.5.6). send() with the synchronous
flag starts the fetch as usual (`synchronous` in the descriptor: the
request's hops start at once even when all of the runner's slots are
taken, since the slots free up in tasks that do not run meanwhile) and
calls `natives.fetchWait`, which asks the environment's `WaitForFetch`.
The page's (`TScriptFetches.Wait`) is a nested pump: the loop's
`RunMatchingTask` runs the oldest queued task that
`TFetcher.TaskServesJob` says carries that job's work (its start, its
hops' heads, data and ends found by hop, local file pieces, a service
worker's answer: data descending from `TFetchJobTaskData`) with no
microtask checkpoint, and `WaitForPostedTask` blocks until a network
thread posts more; timers, other fetches and every other task stay
queued. The events then come at once (readystatechange at DONE, load,
loadend; no loadstart or progress); a failure throws NetworkError
(TimeoutError past a worker's timeout). A document may not give a
synchronous request a timeout or a responseType (InvalidAccessError).
An environment that cannot wait (the host test's) leaves the request
asynchronous with a console warning.

**WebSocket** (WebSockets Standard over libhttp's `Http.WebSockets`).
The platform script `63-websocket.js` has WebSocket and CloseEvent; the
interface exists only where the environment opens connections
(`TScriptEnvironment.SupportsWebSockets`: pages and worker agents, not
the bare test environment). Worker scopes share the window's WebSocket,
WebSocketStream and EventSource through constructors that resolve a
relative URL against the worker's (65-workers.js). `Web.Script.PageSockets` makes the handshake
the document's request: upgrade-insecure-requests, HSTS (ws: becomes
wss:), mixed content (ws: from a secure context fails), CSP
connect-src, then a channel of the page's `TWebSocketChannels`
(`Web.Fetch.WebSockets`) with the document's origin and SameSite
context. A blocked or failed connection fires error, then close 1006.
bufferedAmount counts what send() queued and goes down as the
connection reports bytes written; binaryType gives Blobs or
ArrayBuffers; a document that is left closes its sockets with 1001.

**WebSocketStream** (`64-websocket-stream.js`, over the same WebSocket):
opened resolves to the readable (strings and Uint8Arrays), the writable
(strings and buffer sources), protocol and extensions; closed to
{ closeCode, reason } after a clean close, else both reject with a
WebSocketError (a DOMException with closeCode and reason). close(),
closing or aborting the writable, cancelling the readable and an abort
signal before it opened close the connection. Received messages queue
without limit: there is no backpressure toward the network.

### Loading documents and subresources

`Web.Loading.Documents` loads one document (`TDocumentLoader`, a
`TLoadingContext`: the document, window, fetcher, sink, client, base
URL, settings and the load event delay count that every loader shares):

- HTML streams into the parser as it arrives; a transport charset lets
  the parser start after three bytes (otherwise it waits for its 1024
  byte prescan). While the encoding is tentative the bytes are kept; a
  late meta charset that changes what was decoded empties the tree and
  parses the kept bytes again in the new encoding (`Restarts`,
  `OnRestarted`). text/plain and the text-like types become a `<pre>`
  the decoded text is appended to; images an image document.
- **Feeds** (`Web.Feeds.*`): a top-level document of type
  application/rss+xml, application/atom+xml or application/rdf+xml, or
  of text/xml or application/xml whose first element (after the prolog)
  is `<rss>`, Atom's `<feed>` or RSS 1.0's `<rdf:RDF>` (the fetcher
  sniffs it, as Firefox does, unless nosniff), is shown as a preview
  page instead of an XML tree (`ContentFeed`): the bytes are kept, then
  decoded (a byte order mark, the transport charset, the XML
  declaration's encoding, UTF-8), parsed as XML apart from the page and
  read (`Web.Feeds.Model`: RSS 0.9x/2.0, RSS 1.0, Atom 1.0; titles,
  links resolved against the feed with only http and https kept, dates,
  authors, summaries as plain text with the markup and scripts dropped),
  and `Web.Feeds.Preview` writes the HTML page that is parsed as the
  document: a box saying what a feed is, the feed's title and
  description, each item. Everything from the feed is escaped text and
  the page has no scripts. A feed in a frame stays XML.
- The end: readyState interactive (readystatechange), the deferred
  scripts, DOMContentLoaded (bubbling to the window), then, once
  nothing delays the load event and no async or in-order script waits,
  readyState complete, load at the window, pageshow. `Abort` stops it
  all. The DOM's document gained `ReadyState`, `DefaultView` (the window
  is the parent of its events, except load), `TargetElement` (:target)
  and a `BrowsingContext` slot.
- `Web.Loading.Observers` turns tree changes into loads: links, images
  and picture sources, scripts, base (the base URL is the first base
  href, kept current), meta (Content-Security-Policy, referrer,
  refresh), title (title changes are reported once per task).

Subresources, each delaying the load event while it loads:

- Style sheets (`Web.Loading.StyleSheets`): `<link rel=stylesheet>`
  without alternate or disabled, with its media (non-matching sheets
  are still fetched, at a low priority), crossorigin and referrerpolicy.
  The response must be text/css outside quirks mode, is decoded by the
  CSS fallback rules (`Web.Loading.TextDecoding`: BOM, charset,
  @charset, the document's encoding), parsed by libcss, and its @import
  chain loaded (supports() honoured, cycles cut, 16 levels) and hung on
  the rules before the sink gets the sheet; load or error fires at the
  link. Parser-inserted sheets block scripts until loaded.
  `LoadImportsOf` loads the imports of a `<style>` sheet for the style
  side.
- Images (`Web.Loading.Images`, `Web.Loading.Srcset`): srcset with x and
  w descriptors, sizes (media conditions; px, em, rem, vw, vh, vmin,
  vmax), `<picture>` sources by media and type, chosen for the device
  pixel ratio; fetched with image sniffing, decoded by libimage on a
  worker thread (at most 3 at once, the rest waiting; on the page thread
  when no thread can be had) (orientation, sRGB), scaled down there when larger than
  twice the width and height attributes at the pixel ratio (without
  them, than `UnsizedImageSide`, 2048 CSS pixels at the pixel ratio: a
  product photo of 46 MB decoded is 9.7 MB; never more than
  MaximumImageSide); the natural size is the original's over the chosen
  density. load or error at the element; loading=lazy waits for
  `LoadLazyImage`: a web view (settings' `LazyImagesByView`, which
  frames' navigables inherit) loads the lazy images of its document and
  its frames' within 1250 CSS px of the viewport, checked each frame and
  after scrolls, where they are drawn (`WebView.LazyImages`, no
  controls, so the web load test drives it); a frame's must be near its
  own viewport and near the top-level one too, so a frame scrolled out
  of sight loads none; one without a box waits; a page no view shows
  loads them at its load event. The first six images get the
  urgency of visible ones. SVG files (found by content, libsvg's codec)
  come back as scalable images and are never scaled down; srcset and
  `<picture>` accept image/svg+xml. AVIF is not decoded, and neither
  the Accept header nor the supported types claim it, so pages fall
  back to the formats that are.
- Fonts (`Web.Loading.Fonts`): @font-face src lists (url() and format();
  local() is the sink's), the first supported source fetched in CORS
  mode, the next tried on failure; the bytes go to the sink. A sink
  that lays text out (the layout sink) takes each face to start later
  (`DefersFontFace`) and declares it in `Web.Text.LazyFaces`: when
  layout picks the font of a font-family list (`TextFontOf`), the first
  family with declared faces starts those nearest the weight and slant
  whose unicode-range covers Latin text (unless a loaded face of the
  family is as near), and a character no loaded subset has starts the
  subset that covers it; a face on its way stays listed so a farther
  one does not start. Only started faces delay the load event; when one
  arrives the fonts are chosen again (fonts whose characters took
  fallbacks too) and layout runs again. Linked
  and `<style>` sheets alike, with their imports (web-layout.md).
- The favicon (`Web.Loading.Icons`): after parsing, the link rel=icon
  whose sizes fit 16 CSS pixels at the pixel ratio best (else any, else
  the last), or /favicon.ico; decoded and handed to the observer (an
  SVG icon as a scalable image, which the browser's tabs draw again at
  their size).
- Scripts (`Web.Loading.Scripts`): "prepare the script element" without
  running anything - a `TScriptExecutor` (the JavaScript engine) runs
  them; without one scripting is off and noscript parses as markup.
  Classic, module and importmap types, nomodule, external fetches
  (classic ones no-cors or by crossorigin, decoded by charset or the
  document's encoding; modules in CORS mode, UTF-8), and the standard's
  lists: the pending parsing-blocking script (the parser pauses until it
  is fetched and no style sheet blocks scripts), deferred scripts and
  parser-inserted modules after parsing in order, async ones as they
  come, script-inserted ones in order. load and error at the element.
  `FetchScript` is for the executor's module imports.
- `Web.Loading.Preloads`: `<link rel=preload>` and the preload scanner,
  which reads, each time the parser pauses for a script, the parser's
  unparsed input from where it stopped (`THtmlParser.UnparsedText`,
  document.write's text included), then the bytes arriving meanwhile
  (link stylesheet and preload, script src, img src and srcset, base)
  and starts their fetches at urgency 6; the real loader claims such a
  fetch (done or still arriving) instead of fetching again.
- Priorities (`Web.Loading.Priorities`): the document 0; render-blocking
  sheets and parser-blocking scripts 1; fonts and other sheets 2;
  visible images and async scripts 3; deferred scripts 4; other images
  and non-matching sheets 5; speculative fetches 6; icons 7;
  fetchpriority moves one step; documents and images are incremental.

The style and layout side gets the results through `TResourceSink`
(`Web.Loading.ResourceSink`): `StyleSheetLoaded` (the sink owns the
sheet, imports in place), `StyleSheetRemoved`, `ImportsLoaded`,
`ImageLoaded` (the sink owns the image; natural size, density, URL),
`ImageFailed`, `ImageRemoved`, `FontLoaded`, `FontFailed`,
`FontFormatSupported` and `MediaEnvironment` (viewport, pixel ratio,
preferences). `TNullResourceSink` drops everything.

### Navigation

`Web.Navigation.Navigables` is a top-level navigable (a tab, a web
view): its active document, window (`Web.Navigation.Windows`: the event
target the bindings will wrap, owner of the timers and frame callbacks)
and session history (`Web.Navigation.SessionHistory`: entries with URL,
title, scroll position, document id and a pushState slot; at most 50).
`Navigate` only scrolls for a fragment change (a new entry of the same
document, :target, hashchange); otherwise it fires beforeunload (asking
the observer when the page wants to stay), fetches the navigation
request (navigate mode, credentials included, sniffed) and makes the
response the new document - HTML, text, an image, a network error page
(`Web.Navigation.ErrorPages`), nothing for 204 and 205, a download for
attachments and types it cannot show - after pagehide and unload of the
old one, whose timers and fetches stop. `Back`, `Forward` and
`Traverse` go between entries (same-document ones without loading:
popstate, hashchange; others load again preferring the cache), `Reload`
revalidates (or bypasses the cache), `Stop` stops, and a meta refresh
navigates after the load, replacing the entry. The first document is
about:blank, replaced by the first navigation. `TNavigableObserver`
tells the browser or web view: `LocationChanged`, `TitleChanged`,
`LoadingStateChanged` (requesting, receiving, interactive, complete),
`DocumentChanged`, `FaviconChanged`, `HistoryChanged`,
`ScrollToFragment`, `RestoreScrollPosition`, `ConfirmUnload`,
`DownloadRequested`, `NavigationFailed`; the web view saves the scroll
position with `SaveScrollPosition` before leaving.

`Web.Navigation.Pages` (`TWebPage`) puts a loop, a fetcher over a shared
`TNetworkContext` and the navigable together for an embedder: set
`OnWake` (called on any thread: post yourself a message) and
`OnRenderingRequested`, call `ProcessPendingWork(BudgetMilliseconds)` on
that message, on a timer after `MillisecondsUntilNextTimer`, or when
idle, and `RenderingOpportunity` when a frame can be painted. `Run`
waits for work itself (programs without a GUI loop).

**Subresource Integrity.** A request with integrity metadata (a
script's or style sheet's integrity attribute, fetch()'s option) has
its response and body held in the fetcher (`TellResponse`/`TellBody`)
until the body is whole; `Web.Fetch.Integrity` checks it against the
strongest algorithm listed (sha256, sha384, sha512; unknown or
malformed items ignored), and a body that does not match, or an opaque
response, reaches the consumer as a network error. The preload scanner
leaves elements with an integrity attribute alone.

**Blob URLs.** `URL.createObjectURL` registers the blob's bytes and
type in the process's blob URL store (`Web.Fetch.BlobUrls`, through the
registerBlobUrl native) besides the realm's own map, so any fetch -
an image, a script, a worker, a frame, a font - at a blob: URL gets a
basic response from `SchemeFetch` (GET only). revokeObjectURL removes
the entry, and a script context that goes revokes what it made.

**Opaque response blocking.** A cross-origin no-cors response (opaque)
for anything but a document or frame is refused as a network error
(`Web.Fetch.OpaqueBlocking`) when no element could use it: a MIME type
ORB never sniffs (PDF, archives, office documents, event streams),
HTML, JSON or XML under nosniff, or a 206 of a type that is not media
or an image. ORB's body sniffing for the rest is not done.

Not yet: bfcache,
pushState/replaceState (the entries have the slot), `<object>`/`<embed>`
documents.

**Animated images.** GIF, APNG and animated WebP decode on the image
thread into whole frames (`Web.Loading.ImageAnimations.FlattenAnimation`:
composited, scaled down with the image, delays of 10 ms or less as
100 ms; past 96 MB of frames only the first is kept). The sink gets a
TAnimatedImage whose own pixels are the first frame and
`TLoadedImageInfo.Animated`; a painter asks `AnimationFrameAt` which
frame to show for the time since the image arrived and when the next
change is due (the web view's drawing side).

**Form submission.** `Web.Forms.Submission` is the encoding half that
the web view (`WebView.Forms`, a click or Enter) and the bindings
(`form.submit()`, `requestSubmit()`) share: the method and enctype
(formmethod and formenctype first), the encoding (the first
accept-charset label that names one, else the document's), and the
entry list as a urlencoded query or body, multipart/form-data (names
escaped, values in the encoding with `&#N;` for what it lacks, a file
input without a file as an empty file named "") or text/plain. A
scripted POST goes through `TScriptEnvironment.NavigateWithBody` to
the target's navigable. Each side builds the entry list from its own
control state; `_charset_` hidden inputs get the encoding's name.
`Body.formData()` parses multipart/form-data bodies back
(platform/50-fetch.js), and `new FormData(form)` lists file inputs. Service workers see a navigation before the network
(see "Workers, caches and service workers").

`htmldump [-s] [-e] [-c CHARSET] [-f CONTEXT] FILE` parses a file and
prints its tree in the html5lib format (`-s` the serialization, `-e`
the parse errors, `-c` the transport charset, `-f` a fragment in an
HTML context element).

### Script bindings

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
the properties by camel-cased, dashed and -webkit- names are answered by
the wrapper rather than an accessor pair each), the hyperlink URL parts,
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
cells of its heap).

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
| 30-window | Image, Option and Audio factories; requestAnimationFrame at the window's rendering opportunities (a 16 ms beat without them); requestIdleCallback; Screen; matchMedia with change events; the CSS namespace (supports through libcss, escape); Crypto (getRandomValues, randomUUID, subtle.digest with libcryptography); navigator plugins, mime types, permissions, sendBeacon |
| 35-fonts | FontFace, FontFaceSet, document.fonts (settled at once: style sheets' fonts are the loader's) |
| 40-streams-blobs | ReadableStream (default readers, tee, pipes, async iteration), WritableStream, TransformStream, TextDecoderStream and TextEncoderStream; Blob, File, FileReader, blob: URLs; FormData |
| 50-fetch | AbortController and AbortSignal (abort, timeout, any), Headers (guards, forbidden names), Request, Response (the body mixin, clone with tee), fetch(), XMLHttpRequest (all response types; synchronous requests too) |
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
| 79-media-elements | HTMLMediaElement per the HTML spec over the native media backend (media.md, "Web media"): the load algorithm (abort, emptied, pending play promises rejected), resource selection (src attribute, `<source>` children with type and media, waiting for a source, a stable state first), networkState and readyState with their events (loadstart, durationchange, resize, loadedmetadata, loadeddata, canplay, canplaythrough, playing, waiting, timeupdate every 250 ms, seeking, seeked, ended, progress, suspend, error), play()/pause() promises, autoplay (muted only), loop, preload=none deferral, currentTime and fastSeek clamped to seekable, buffered/seekable/played TimeRanges, volume, muted, playbackRate, the poster flag, MediaError, getVideoPlaybackQuality. Without a backend (no libwebmedia) every source fails as unsupported. Natives: `Web.Script.NativeMedia`; the player's notices come through `Web.Media.Elements` (a session per element, its image provider, the element kept alive while playing); `Web.Media.Mutations` watches src changes and inserted sources; `Web.Media.Resources` is the ranged, bounded resource stream |
| 79-media-controls | The native controls of a media element with `controls`: pointer state per element, hover, dragging the seek and volume tracks, clicks (play, mute, fullscreen, the picture), double click to fullscreen, keys when focused (Space/k, arrows, Home/End, m, f), the bar hiding while playing; the painter draws them from `TMediaSession.Controls` (`Web.Media.Controls` geometry, `Web.Paint.MediaControls`), `natives.mediaControlsHit` answers what is under a point |
| 79-media-source | Media Source Extensions (media.md, "Media Source Extensions"): MediaSource, SourceBuffer, SourceBufferList, ManagedMediaSource, ManagedSourceBuffer, BufferedChangeEvent; createObjectURL of a MediaSource; the element's buffered, seekable and duration from the source |
| 80-structured-serialize | StructuredSerializeForStorage and StructuredDeserialize to and from bytes (see "IndexedDB, the Cache API and navigator.storage") |
| 81-indexeddb-keys | IndexedDB keys as byte strings that sort as keys, key paths, IDBKeyRange |
| 82-indexeddb-backend | the requests to the storage service and their replies, its notices, tasks that are never clamped |
| 83-indexeddb | IDBFactory (open, deleteDatabase, databases, cmp), IDBDatabase, IDBTransaction, IDBRequest, IDBOpenDBRequest, IDBVersionChangeEvent, DOMStringList |
| 84-indexeddb-stores | IDBObjectStore, IDBIndex, IDBCursor, IDBCursorWithValue |
| 85-storage-manager | StorageManager (navigator.storage: estimate, persist, persisted) |
| 86-cache-storage | CacheStorage (window.caches) and Cache |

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
(`RequestFullscreen`, `RequestPointerLock`: granted, denied without a
user gesture, or unsupported); removing the element, or the host
leaving the mode by itself (the platform callbacks onFullscreenEnded and
onPointerLockEnded) ends it. A sandboxed frame locks the pointer only
with allow-pointer-lock. The web view asks the browser (which then
fills the screen with the page alone) and locks the pointer through the
display server (see the web view and the display server's pointer
lock); Escape leaves the lock, else fullscreen.

**Rejected promises** (HTML 8.1.4.7): a promise left rejected at a
checkpoint gets a task (`natives.onUnhandledRejection`) that fires
unhandledrejection unless the promise got a handler meanwhile
(`natives.promiseIsHandled`); one still unhandled after its event joins
the outstanding set. libjavascript lists a rejected promise whose first
handler comes after it left the unhandled list
(`TJsEngine.TakeLateHandledRejections`); the checkpoint hands those to
`natives.onRejectionHandled`, which fires rejectionhandled in a task for
the outstanding ones.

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

### Tests

`make web-test` (in `make test`) builds `tools/WebTest` on the host
against the library's sources. Its tree construction cases are in the
html5lib format (`tools/WebTest/tree-construction/*.dat`, written from
the standard's algorithm: misnested formatting and the adoption agency,
tables and foster parenting, templates, foreign content, character
references, raw text elements, comments, doctypes and document modes,
fragments); each case is parsed whole and again one byte at a time, and
some are checked for the document mode (`#mode`) or for parsing their
serialization again (`#roundtrip`). The other checks cover the decoders
(error cases, in pieces), labels, the prescan and sniffing, the
parser's encoding changes and restarts, the DOM's mutation algorithms
and their errors, UTF-16 offsets, attributes and Attr nodes, ids,
live collections, classList, cloning and comparison, namespaces, the
observer hook, node lifetime, the script hook with document.write and
pausing, innerHTML and friends, event dispatch, and serialization. The
test prints the parser's speed and bytes per node ("perf" lines): on the
build machine about 2.3 million nodes (20 MB of HTML) per second.
