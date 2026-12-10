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
  source, as uBO injects it), helper dependencies and flags (requires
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
report-to and set-cookie, as in uBO). With `$replace=` filters (text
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
path. In a page (`WebView.ContentBlocking.Pages`) a `TPageFilterer`
watches the document (nodes added or removed; attributes with
`:watch-attr()`) and runs the filters in a task 16 ms after a change
(changes in between share the run; a task asks no frame and no layout),
with uBO's time budget per filter. Picked elements get two attributes
(a random master token and a style token, `WebView.ProceduralHiding`)
matched by rules in the page's user sheet; elements no longer picked
lose them.

**Scriptlets in pages.** `PageContextStartedHook` (chained) runs a
document's scriptlet script in its realm as soon as its script context
exists, before the parser makes anything, in every frame; a frame
without a URL of its own (about:blank) takes its parent's.

**Pop-ups.** `window.open` and links that open a new tab or window
(`WebView.Engine`) ask `JudgePopup`: `$popup` filters on the new page,
`$popunder` filters on the opener (uBO's fuller popunder logic, which
watches the opener tab, is not translated).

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

## Still to do

There is no user interface yet (toolbar button and popup, per-site
switches, dynamic rules, element picker, logger, settings page), the
browser does not yet fetch or update lists itself, blocked frames and
images are not collapsed, `:xpath()` has no XPath engine to run on and
`:matches-prop()` matches nothing, scriptlets with `>>` (ancestor
frames) are not filed, and uBO's isolated-world scriptlets run in the
page's own realm. TODO.md ("Content blocker") lists it all.
