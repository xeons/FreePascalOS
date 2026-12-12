# Web engine (libweb): DOM, loading and scripts

<!-- summary: Atoms, encodings, the DOM, the HTML parser, event loop, fetching, navigation, tests -->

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
until then; a document frees its listed nodes when it goes. A removed
subtree takes its references off its old ancestors as soon as it is
unlinked, before the removing steps run: those steps may release
references inside it (the image loader forgets a loaded image), and a
release made after the unlink stops at the subtree's root, so counts
moved later stayed on the old ancestors for good and kept the whole
document alive (cnn.com's home page after a click; the web load test's
"navigated away" checks that the old document is freed). Trees are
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
- Scripts resolve URLs against the first base element with an href
  (`Web.Bindings.UrlResolution`), which a document keeps found until a
  base element is connected, disconnected or has its href changed
  (`TDocument.BaseGeneration`): a page resolving many URLs walked its
  whole tree each time (about 1 % of YouTube's page thread).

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
- Script preparation (`Web.Script.Preparations`): an external classic
  script of 48 KiB or more is parsed on a thread of its own when its
  source has come (`TScriptExecutor.PrepareClassicScript`), as Firefox
  compiles scripts off the main thread; the script waits as "not ready"
  while the page thread runs other tasks, and a networking task makes it
  ready when the parse is done. Running it compiles the tree made
  (`TJsEngine.EvaluatePrepared`). On YouTube's watch page the one long
  task left (the 11 MB bundle running) no longer holds the network
  data behind its parse: playback about 1.4 s earlier.
- The code cache (`Web.Script.CodeCache`, `Web.Script.CodeSaving`,
  `Js.CodeSerialization`): with a store (`ScriptCodeStore`, set by the
  embedder) the preparation thread first digests the script's text
  (SHA-256) and looks the script up by URL; an entry is used only when
  it is whole, of this engine build and of this very text
  (`DecodeCodeEntry`: magic, the engine's identity, URL, digest, length
  and SHA-256 of the bytes). On a hit the thread only decodes the text
  and the engine makes the code from the bytes. The code a prepared
  script ran as is kept, and the page's saver writes it to the store 5 s
  after it ran (when the start of the page has compiled the functions
  it calls; written again only when more were compiled), or when its
  document stops. Stores: in memory (`TMemoryScriptCodeStore`, one entry
  per URL, least recently used out past its budget); in a folder
  (`TFolderScriptCodeStore`, a file per key written to a temporary file
  and renamed, the oldest files out past its budget; `webbrowse
  --script-cache DIR`); and the content process's
  (`WebContent.ScriptCode`): memory (64 MiB, an eighth of its memory
  limit at most) and the browser process. A preparation asks the
  browser when it starts (`Prefetch`, IpcScriptCodeLoad from the page's
  thread); the answer (IpcScriptCodeEntry) comes as a message, and the
  preparation thread waits for it at most 2 s after digesting the text.
  Code to keep goes to the browser too (IpcScriptCodeSave). The browser
  (`WebView.NetworkService`) keeps entries in the profile's
  `script-code` folder (256 MiB) keyed by the site the process is
  locked to and the URL, so a renderer is only handed code its own
  site's processes made (code is not checked as code: a compromised
  renderer could hand over anything, but only to itself); a URL of
  another site is refused. While private browsing nothing is kept or
  handed out (`SharedScriptCode` is nil), and clearing the HTTP cache
  clears the folder. The content process notes on standard error how
  many scripts ran from the cache. Measured with webbrowse (3 runs
  each): YouTube's script time 4.0 to 3.3 s warm, the load event about
  250 ms earlier, playback about 0.4 s earlier; YouTube serves a
  different module set on some loads (its experiments), which misses.
  Not cached: scripts under 48 KiB and inline scripts.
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

The bindings that put the DOM and the window in front of
libjavascript (WebIDL tables, wrappers, script contexts, frames,
isolated worlds, platform scripts) are in
[web-script-bindings.md](web-script-bindings.md).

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
