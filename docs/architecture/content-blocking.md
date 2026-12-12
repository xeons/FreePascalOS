# Content blocking

<!-- summary: the browser's content blocker (uBlock Origin's filters): libcontentblocking, filter images, fetch and style hooks, bundled lists -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Content blocker (libcontentblocking)

The browser blocks ads, trackers and malware the way uBlock Origin does,
natively: libcontentblocking (`userland/lib/contentblocking`,
`libcontentblocking.so`, units `ContentBlocking.*`) reads filter lists in
uBO's syntax (EasyList/Adblock Plus syntax, uBO's extensions, hosts
files) and compiles them into a **filter image** that is matched in
place. Its semantics are translated from uBO
(https://github.com/gorhill/uBlock, GPLv3, Raymond Hill); the units
derived from it say so in their headers and carry no Platform Linking
Exception. It is plain Pascal (the RTL, Classes, SysUtils, libhttp's
public suffixes and libjavascript's regex engine for regex filters), so
the host test and the build-time compiler use the same code.

**Compiling.** `TFilterListCompiler` (`ContentBlocking.ListCompiler`)
takes the lists (each trusted or not: only trusted lists' `trusted-`
scriptlets apply) and gives the image's bytes. `!#if` directives are
evaluated (`ext_ublock`, `cap_html_filtering`, `cap_user_stylesheet`
true, `env_*` false); a line ending in ` \` continues on the next one
indented by four spaces. Duplicate lines go. `$badfilter` works on the
units a filter compiles into, as in uBO: one per request type it names
(with its party), and one per site for a `*$domain=a|b` filter, so a bad
filter naming fewer types or sites cancels only those.

**Network filters.** `ContentBlocking.NetworkParser` and
`ContentBlocking.FilterOptions` parse a filter into a `TNetworkFilter`:
`@@` exceptions, `||` / `|` anchors, `^` separators, `*` wildcards,
`/regex/` patterns, hosts-file lines and bare hostnames, and the options
`$third-party`/`$1p`/`$3p`, `$strict1p`/`$strict3p`, every request type
(`$script`, `$image`, `$stylesheet`, `$xhr`, `$subdocument`, `$ping`,
`$media`, `$font`, `$websocket`, `$object`, `$other`, `$document`,
`$popup`, `$all`, negations), `$domain=`/`$from=`, `$to=`, `$denyallow=`,
`$method=`, `$important`, `$match-case`, `$badfilter`, `$redirect=`
(a block filter plus a `$redirect-rule=` one), `$redirect-rule=`,
`$removeparam=`, `$csp=`, `$permissions=`, `$header=`, `$generichide`,
`$specifichide`, `$elemhide`. Options it does not know make the filter
unsupported (not applied), as uBO does.

**The image.** `ContentBlocking.ImageFormat` (version 5) lays out a
position independent file (little endian, 8-aligned sections addressed
by offset): pooled strings, 32-byte filter records (the rarer options
in a shared extras section, so most filters carry none), domain lists,
and open-addressed hash tables (at most 70% full, 12-byte slots) whose
slot holds a lone filter number itself or points at a counted list:

- the token table: filters by uBO's token of their pattern (the rarest
  whole token, `ContentBlocking.TokenChoice`) and category (action,
  party and type bits, uBO's realms);
- the host table: pure hostname filters (`||example.com^`, hosts lines)
  by the hash of the hostname; they are 4-byte host records (action and
  list), not filter records, and their text is rebuilt when asked;
- the origin table: `*$domain=` filters (uBO's just-origin filters) and
  token-less filters naming only sites, by the hash of each site;
- the cosmetic records and their table, by site;
- a 64 KB presence bitmap of every token and site hash filed, which
  saves most table lookups (whose slots rarely sit in the cache);
- the resources: uBO's redirect resources (web_accessible_resources)
  and scriptlets (src/js/resources), read at build time from uBO's
  sources (`UBLOCK_SOURCES`, by default
  ~/Downloads/sources/ublock-origin/uBlock, never committed) by running
  its ES modules in libjavascript (`ContentBlocking.ResourceLoader`):
  each with its aliases, MIME type, body (a scriptlet's is its function's
  source, as uBO injects it: `Function.prototype.toString`, so also a
  class's whole text when it has no constructor of its own, like
  jsonpath.fn's `JSONPath`), helper dependencies and flags (requires
  trust, redirectable). `TResourceCatalog` finds them by name or alias.

`TFilterImage` opens one from bytes, from memory, or from a file, which
on FreePascalOS is mapped read-only and shared, so every content process
using the same image shares its pages.

**Matching.** `TRequestDetails` prepares a request once (lower-cased URL,
hostname, registrable domain and entity, first or third party to its
document, URL tokens, suffix hashes; the sites of the last request and
document are kept, as a page's requests share them); `TNetworkMatcher`
(`ContentBlocking.NetworkMatcher`) follows uBO's `matchRequest`: block
filters, then exceptions, then important filters, each realm tried in
uBO's four categories (with and without type and party) through the
host, token and origin tables. Behaviour types (`$popup`, `$document`,
`$generichide`...) match only filters naming them. Wildcard and regex
patterns are tried after the cheaper options. `MatchesException` asks
the exception realm alone (the `$document` and `$generichide` checks).

**Modifier filters.** `ContentBlocking.Modifiers` follows uBO's
`matchAndFetchModifiers`: the filters of one modifier's realm that
apply, less those exceptions cancel (an exception without a value
cancels all but the important ones). On it: `ChooseRedirect` (the
highest ranked `$redirect-rule=`, "name:priority", important ones first
and exceptions over plain ones; `none`; a trusted-only resource only
from a trusted list), `FilterQuery` (`$removeparam=`: a name, `~name`,
`/regex/`), `TransformUrl` (`$uritransform=`), `SkipUrl` (`$urlskip=`
and its steps: `?param`, `&index`, `/regex/`, `-base64`,
`-uricomponent`, `+https`, `-blocked`), `PolicyValues` (`$csp=`,
`$permissions=`), `ReplaceValues` (`$replace=`). `TNetworkMatcher`'s
`MatchHeaders` is uBO's `$header=` (a name, a value or `/regex/`, `~`
negation). `$replace=`, `$urlskip=` and `$uritransform=` filters are
dropped from lists that are not trusted (only uBO's own are).

**Scriptlets.** `ContentBlocking.Scriptlets` splits a `+js()` body as
uBO's `ArglistParser` does (quotes ' " and backquotes, `\,` escapes)
and makes one script of a page's calls: uBO's wrapper with
`scriptletGlobals`, each function the scriptlets need once (their
helpers, `safe-self.fn` and so on, by dependency), then each call in a
try of its own. A scriptlet requiring trust (`trusted-...` and the few
uBO marks) runs only from a trusted list; `#@#+js(...)` cancels its
call, `#@#+js()` every call of the page.

**Extended filters.** `ContentBlocking.CosmeticCompiler` files element
hiding (`##`, `#@#`), procedural (`:has-text()`, `:upward()`,
`:xpath()`, ABP's `#?#` spellings converted), `:style()` (and AdGuard's
`#$#`), scriptlet (`##+js()`) and HTML (`##^`, `##^responseheader()`)
filters under each site they name (a `~site` as an exception there); a
generic hiding filter goes to the generic selectors, `*##` filters to
every site. `ContentBlocking.CosmeticMatcher` gives what a page gets
(its hostname, parent domains, entities and `*`, less exceptions) and
the CSS of the generic and specific hiding filters.

## Content blocking in the engine

**Requests.** libweb asks `ContentBlockingHook`
(`Web.Fetch.BlockingHook`) in main fetch, after the Content Security
Policy's check (so again for each redirect), and in a WebSocket's
handshake: allow, block (a network error: "blocked by the content
blocker" in the network log) or redirect to a data: URL. The hook is
`TContentBlocker` (`WebView.ContentBlocking`), which gives each request
uBO's type from its destination and initiator (`fetch` and XHR are
`xmlhttprequest`, beacons `ping`), its document (a frame's request is
judged against the frame's parent; a top-level document against itself)
and takes a lock (fetchers of several threads share the matcher, whose
regex cache is not thread safe). A page with a `$document` exception has
every request let through. A blocked request with a `$redirect` rule is
answered by the resource as a data: URL; an allowed one goes where
`$urlskip=` (documents), `$uritransform=` and `$removeparam=` send it.

**Responses.** When the final response's headers are in
(`HandleFinalHead`), the fetcher asks `JudgeResponse`: a `$header=`
filter makes the response a network error (not for the top document,
as in uBO); a document or frame gets a Content-Security-Policy and a
Permissions-Policy header with its `$csp=` and `$permissions=` values;
`##^responseheader()` removes a header (only location, refresh,
report-to and set-cookie, as in uBO). With `no-large-media` on for the
page, an image or media response larger than the limit (Content-Length)
fails as "large media held back by the content blocker"; a CSP report
(destination `report`) is refused where `no-csp-reports` is on for the
report's own host (the default rules have `no-csp-reports: * true`, as
uBO's Firefox defaults). With `$replace=` filters (text
types) or HTML filters (an HTML document), the hook gives a body filter
(`TResponseBodyFilter`): the fetcher hands it the whole body and gives
the consumer what it makes of it at the end (Content-Length dropped).
HTML filters (`WebView.HtmlFilters`) parse the document, remove what
their selectors (CSS or procedural) pick and serialize it in UTF-8 (the
header then says so).

**Procedural filters.** `WebView.ProceduralCompiler` (uBO's
`ExtSelectorCompiler`) compiles a procedural selector into the CSS it
starts from, its tasks (has-text, has/if, not/if-not with procedural
contents, matches-attr, matches-css and its -before/-after forms,
matches-media, matches-path, min-text-length, others, shadow, upward,
watch-attr, xpath, and spath for CSS between operators) and its action
(hide, `:style()`, `:remove()`, `:remove-attr()`, `:remove-class()`);
`WebView.ProceduralSelectors` (uBO's `PSelector`) runs them on a DOM,
asking an environment for computed styles, media queries and the page's
path, script properties (`:matches-prop()`: the page's own value at a
dotted path from the element, read through the realm's getters as uBO
does) and XPath (`:xpath()` runs `Web.Dom.XPath`, below). In a page
(`WebView.ContentBlocking.Pages`) a `TPageFilterer`
watches the document (nodes added or removed; attributes with
`:watch-attr()`) and runs the filters in a task 16 ms after a change
(changes in between share the run; a task asks no frame and no layout),
with uBO's time budget per filter. Picked elements get two attributes
(a random master token and a style token, `WebView.ProceduralHiding`)
matched by rules in the page's user sheet; elements no longer picked
lose them.

**Scriptlets in pages.** `PageContextStartedHook` (chained) runs a
document's scriptlet script in its realm as soon as its script context
exists (and the scriptlets uBO registers for the isolated world in the
page's isolated world, below), before the parser makes anything, in every frame; a frame
without a URL of its own (about:blank) takes its parent's. A frame also
gets the scriptlets filed as `ancestor>>##+js(...)` for the hostnames
(and their parent domains and entities) of the http(s) pages above it,
as uBO's scriptlet retrieval with `request.ancestors`; only scriptlets
are filed that way. The page's scriptlets are one script, so one that
does not compile stops them all: that is written to standard error
(`[content blocker] the scriptlets of URL failed: ...`), as a
`[native code]` helper once stopped every YouTube scriptlet.

**Isolated-world scriptlets.** uBO registers some scriptlets for the
isolated world (`world: 'ISOLATED'`: set-attr, remove-class,
href-sanitizer, the cookie and storage setters, prevent-refresh,
trusted-click-element and others), where they run in Chromium as
content scripts do. The resource reader keeps the flag
(`ResourceIsolatedWorld`), `AssembleScriptlets` makes one script per
world (`TScriptletWorld`), and the page hook runs the isolated one with
`RunInIsolatedWorld` (`Web.Script.IsolatedWorlds`): a realm of its own
in the page's engine over the same document and window, with its own
globals, built-ins and DOM wrappers, so a page that patches
`Element.prototype` or a node's wrapper cannot reach or fool the
scriptlet, and the scriptlet's helpers are not visible to the page.
Both worlds see the same DOM, and listeners of both are called for the
same events, each with its own event object. See "Isolated worlds" in
web-script-bindings.md.

**Blocked elements.** A refused image, frame, embed or object
(`Web.Loading.BlockedElements`: the loader passes the element and the
error text to a handler) is collapsed by `WebView.BlockedElements`
(uBO's domCollapser): an attribute of the master token's makes it
`display:none` through the page's user sheet. An image, audio or video
held back by `no-large-media` gets uBO's placeholder style instead; a
click on it lets large media through for five seconds and reloads it.

**XPath.** `Web.Dom.XPath` is an XPath 1.0 evaluator over the DOM:
`.Values` (the four types, conversions, document order), `.Steps` (the
13 axes but namespace, node tests, predicates; HTML names match in any
case), `.Operators`, `.Functions` (the core library; `id()` and `lang()`
give nothing) and `.Parser` (the grammar, operator names told apart by
place; variables are refused). Prefixes are not resolved: names match by
their local part. `document.evaluate`, `createExpression`,
`createNSResolver`, `XPathEvaluator`, `XPathExpression` and
`XPathResult` (`platform/71-xpath.js` over the native
`xpathEvaluate`, `Web.Script.NativeXPath`) give it to pages; iterators
are snapshots.

**Pop-ups.** `window.open` and links that open a new tab or window
(`WebView.Engine`) ask `JudgePopup`: `$popup` filters on the new page,
`$popunder` filters on the opener. As uBO does, the browser then
watches the pop-up and its opener (`Browser.PopupWatch`): whenever
either goes to another address within ten seconds of the last check
(the ten seconds start again), the pop-up is judged against `$popup`
filters and the opener against `$popunder` ones (`JudgePopunder`, which
also counts a `$popup` filter naming the opener's own hostname), and
the tab or window found blocked is closed.

**Element hiding.** `CosmeticSheetProvider` (`Web.Layout.Resources`)
gives a document its sheets when its resources are made, at user origin:
the generic hiding selectors, one rule each (a selector the engine
rejects drops its rule only), parsed once per process and shared by every
document (`AddUserStyleSheet(Sheet, Shared)`), or a sheet of its own
without the selectors a page excepts; and a sheet of the page's own
hiding and `:style()` filters. `$generichide`, `$specifichide`,
`$elemhide` and `$document` exceptions are honoured.

**Processes.** A content process maps the image before it enters its
sandbox (which then allows reads only under /lib and /etc) and reads the
public suffixes then too; the browser maps it for pages it loads itself.
The browser's `BlockContent` setting (on) reaches content processes as
`--block-content` / `--no-block-content`.

## Filter lists

`userland/data/contentblocking/filter-lists.list` is uBO's catalogue of
lists (`assets/assets.json`), each with its group, whether it is on by
default, whether its licence allows redistribution, the licence, its
address and the days between updates. uBO's default set: uBlock filters
(ads, badware, privacy, unbreak, quick fixes; GPLv3), EasyList and
EasyPrivacy (GPLv3 or CC BY-SA 3.0), the Online Malicious URL Blocklist
(CC0), and Peter Lowe's list, whose terms grant no redistribution, so it
is never bundled.

`make filter-lists` (`scripts/fetch-filter-lists.py`) downloads the
default redistributable lists from their official addresses (with the
`!#include` files uBO's lists pull in) and the Public Suffix List into
`~/Downloads/sources/filter-lists`, never into the repository. The
userland build then compiles them on the build machine
(`tools/ContentBlockingCompile`) into
`build/ARCH/user/filters/default-filters.image`, which the system disk
carries as `/lib/contentblocking/default-filters.image` with the
catalogue, `licences/` (a note per list and the GPL's text), the
download's MANIFEST and the Public Suffix List (also in
`/usr/share/publicsuffix`). Without a download only the catalogue goes.

**Measurements** (the host, `make content-blocking-test`, uBO's request
data test: its 2021 lists, 72884 network and 40813 extended filters, and
249134 real requests): 4 requests differ from uBO's own results (a
`$~image`-only filter that uBO's current code keeps typeless, unlike the
uBO that made the results); compiling takes 0.3 s into a 6.2 MB image
(16 MB before image version 5), opening it no time, and a request costs
about 5.4 us (2.4 us of it preparing the request). The 2026 default
lists compile in 0.5 s into a 9.4 MB image (27 MB before), with uBO's
203 resources; their generic hiding sheet is 13956 rules, parsed in
34 ms once per process. Before a page is parsed, looking up its extended
filters and putting its scriptlets together takes 0.015-0.3 ms
(youtube.com: 23 scriptlets, 54 KB of script, run in about 1 ms);
reddit.com's procedural filters ran 9 times for 2 ms in all. With the
default lists bbc.com/news loads 185 requests instead of 283 (load event
4.1 s instead of 6.9 s), theguardian.com 210 instead of 443.

## Dynamic filtering

uBO's firewall, translated from `dynamic-net-filtering.js`,
`hnswitches.js` and `trusted-sites.js`.

**Dynamic rules.** `ContentBlocking.DynamicRules` keeps uBO's rules
(`source destination type action`, types `*`, `inline-script`,
`1p-script`, `3p-script`, `3p-frame`, `image`, `3p`; actions block,
allow, noop) as 2-bit cells per type in a sorted list keyed by
"source destination". `Evaluate` is uBO's `evaluateCellZY`: the
destination and each broader name with type `*` against the source and
each broader name, then the `*` destination with `3p-script` / `3p-frame`,
`3p`, `1p-script`, then the request's own type, then `* * *`. IPv4
addresses broaden by dropping numbers (`ContentBlocking.HostnameParts`).
`CopyRulesFor` and `HasSameRulesFor` are uBO's commit and revert for one
site.

**Site switches.** `ContentBlocking.SiteSwitches`: `no-strict-blocking`,
`no-popups`, `no-cosmetic-filtering`, `no-remote-fonts`,
`no-large-media`, `no-csp-reports`, `no-scripting`, each on or off for a
hostname and inherited by its subdomains ("*" holds the defaults).

**Trusted sites.** `ContentBlocking.TrustedSites`: hostnames, URLs with
`*` (unanchored, as uBO matches them) and `/regex/` lines; the pop-up's
power switch adds or removes the site's hostname (saved in
`trusted-sites.txt` at once). The switch is a `TButton` drawn round (a
bare `TControl` never clicks: it once was one, and did nothing). As in
uBO, a change does not reload the page: a reload button appears beside
the switch once the power or a site switch differs from when the pop-up
opened. Trust goes by the tab's page, as uBO's page store does: a
trusted page's frames get no scriptlets (the topmost http(s) page in the
process, `TopPageUrlOf`) and no response filters (the request's tab URL).

**The policy.** `ContentBlocking.Firewall` puts rules, switches, trusted
sites and the large media limit (default 50 KB) into one text
(`[settings]`, `[trusted]`, `[rules]`), which the browser sends to every
content process (`IpcSetBlockingPolicy`) and gives its own blocker.
`TContentBlocker.JudgeRequest` follows uBO's `filterRequest`: a trusted
page allows everything, `no-remote-fonts` blocks fonts, `no-scripting`
blocks scripts, then the dynamic rules (block, allow, or noop: the
static filters decide), then the static filters. The source of the rules
is the top-level page (the request's top-level origin, with the page's
address remembered per origin). `no-cosmetic-filtering` and trusted pages
get no hiding sheets, `no-popups` refuses `window.open`, `no-scripting`
turns scripting off for the page when it commits. `LargeMediaBlocked`
(Content-Length against the limit) is ready for the response hook.

**Events.** `ContentBlocking.Events` describes what the blocker did
(a request blocked, allowed, redirected or modified, a cosmetic filter,
scriptlet or HTML filter applied: kind, outcome, what decided, type,
party, address, page, filter). `TBlockingEventSink` is the interface
anything reports to; in a content process `WebContent.Blocking` collects
events from every thread and sends each page's batch to the browser
(`IpcBlockingEvents`) at the end of a turn. `TWebView.OnBlockingEvents`
hands them to the browser. The engine's procedural, scriptlet and HTML
filter code reports through `ContentBlocker.ReportEvent` /
`ReportApplied`: cosmetic filters (a site's hiding selector the first
time it matches, checked at most once a second while the logger
listens), procedural filters (the first time they pick something),
scriptlets (`##+js(...)`), HTML filters (`##^...`), redirects with the
filter that redirected, and `$csp=`, `$permissions=`, `$replace=`,
`$header=` and `##^responseheader()` as modifications.

## Lists and the user's image

**Catalogue and schedule.** `ContentBlocking.ListCatalogue` reads the
catalogue (groups, defaults, licences, addresses, update days) and the
lists the user added by address (group "Custom").
`ContentBlocking.ListSchedule` is uBO's `assets.js` schedule: a list's
`! Expires:` (days by default, hours at least 4; uBO turns weeks into
168 days, a bug not copied), else 7 days; the browser checks an hour
apart, first 37 s after starting, one download every 120 s, the most
outdated first. Lists the system carries count as fresh for their update
days after the system was built.

**Downloads.** `Browser.BlockerWorker` downloads on a thread through
libhttp (the profile's network context: the proxy and the HTTP cache
apply) and puts the `!#include` files of the list's own host in place, as
uBO does (`ContentBlocking.ListIncludes`, with a host test). Lists whose terms forbid redistribution (Peter Lowe's, Dan
Pollock's) are only ever fetched this way.

**The user's image.** While the lists in use are exactly the system's
defaults as the system has them and My filters is empty, pages use the
system's image. Otherwise `ContentBlocking.UserImages` compiles the lists
in use (downloads, else the system's copies under
`/lib/contentblocking/lists/`) and My filters (trusted-only filters
there only when the setting allows) into an image on the worker thread,
named anew each time (`user-filters-TIME-N.image` in the profile:
content processes keep the old one mapped). Its signature (lists, their
download times, My filters) avoids compiling again at the next start.
The browser sends the new image to every content process as an open file
(`IpcSetBlockingImage`); it is used for pages made from then on, and new
processes get it as `--filter-image=`. `ContentBlocking.FilterOrigins`
finds the list a filter came from for the logger.

**What the profile keeps.** `~/.settings/browser/contentblocking/`:
`lists.state`, `custom-lists.txt`, `my-filters.txt`, `my-rules.txt`
(permanent rules and switches), `trusted-sites.txt`, `lists/` (the
downloads) and the image with `image.signature`. The settings group
`ContentBlocker/` holds `ShowBadge`, `LargeMediaSize`, `TrustMyFilters`,
`AutoUpdate` and `TotalBlocked`. `ContentBlocking.Backups` writes and
reads all of it as one text file.

## The browser's interface

`Browser.BlockerService` is uBO's background page: it owns the rules
and settings, sends the policy out, counts each tab's page
(`Browser.BlockerPages`) and keeps the logger's events.
`Browser.BlockerLists` owns the lists: the catalogue and states, the
worker, the update schedule and the user's image. Turned on while the
browser runs without it, the blocker sends the image and then the
policy to the content processes already running.

**Toolbar button and pop-up.** The `blocker` toolbar item (in the
default set) shows the page's blocked count as a badge (a `BadgeText`
any `TToolButton` now has) and a grey shield where the blocker is off
for the site. Its pop-up (`Browser.BlockerPopup`): the hostname, the
power switch, blocked on the page and since install, domains connected,
the five switches, the zapper, picker, logger and dashboard, and More,
which opens the dynamic filtering grid (`Browser.BlockerGrid`: rows for
the types and every domain the page used, with blocked / allowed counts
and the global and local cells; a cell's left third allows, its middle
noop, its right third blocks, the same again removes the rule; it
scrolls when the page used more domains than fit) with Save and Undo
for the site's temporary rules. Switches are saved as
they are toggled, as in uBO.

**Element zapper and picker.** `Browser.BlockerPicker`: the engine's
picking mode (`WebView.Engine.Picker.inc`) outlines the element under
the pointer and reports the element pressed with its ancestors; the
zapper hides it at once (Undo brings the last one back, as often as it
was used), the picker lists the site's and generic
cosmetic filters and network filters for its resource
(`ContentBlocking.PickerFilters`), with an editable filter, a live
preview (an overlay user sheet) and Create, which adds it to My filters.

**Logger and dashboard.** `Browser.BlockerLogger` lists every tab's
events newest first (time, tab, type, party, outcome, address, filter,
list), narrowed by outcome and text. `Browser.BlockerDashboard` has the
Settings (badge, automatic updates, trust for My filters, per-site
defaults, the large media limit, backup, restore, reset), Filter lists
(grouped with boxes, when updated or why not, Update now, lists added by
address) and, in `Browser.BlockerTextPanes`, My filters, My rules (the
permanent rules beside the temporary ones; Apply, Save, Undo) and
Trusted sites. Tools has the dashboard, logger and picker; Options >
Content has the switch and a Dashboard... button.

## Still to do

`>>` scriptlets see only the ancestors in the same content process; an
isolated world gets no style sheet objects or canvas rendering contexts
and its requestAnimationFrame callbacks do not run, and a frame's
isolated world sees its own window as `top`. TODO.md ("Content
blocker") lists it all.
