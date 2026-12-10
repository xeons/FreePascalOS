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

**The image.** `ContentBlocking.ImageFormat` lays out a position
independent file (little endian, 8-aligned sections addressed by offset):
strings, filter records, domain lists, and open-addressed hash tables
whose slots point at lists of filter numbers:

- the token table: filters by uBO's token of their pattern (the rarest
  whole token, `ContentBlocking.TokenChoice`) and category (action,
  party and type bits, uBO's realms);
- the host table: pure hostname filters (`||example.com^`, hosts lines)
  by the hash of the hostname;
- the origin table: `*$domain=` filters (uBO's just-origin filters) and
  token-less filters naming only sites, by the hash of each site;
- the cosmetic records and their table, by site;
- a 64 KB presence bitmap of every token and site hash filed, which
  saves most table lookups (whose slots rarely sit in the cache).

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
every request let through.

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
uBO that made the results); compiling takes 0.3 s into a 16 MB image,
opening it no time, and a request costs about 7 us (2.5 us of it
preparing the request). The 2026 default lists compile in 0.5 s into a
27 MB image of 131037 network and 43185 extended filters; their generic
hiding sheet is 13956 rules, parsed in 34 ms once per process.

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
power switch adds or removes the site's hostname.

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
filter code reports through `ContentBlocker.ReportEvent`.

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
uBO does. Lists whose terms forbid redistribution (Peter Lowe's, Dan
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

`Browser.BlockerService` is uBO's background page: it owns the lists,
rules and settings, sends the policy and image out, counts each tab's
page (`Browser.BlockerPages`) and keeps the logger's events.

**Toolbar button and pop-up.** The `blocker` toolbar item (in the
default set) shows the page's blocked count as a badge (a `BadgeText`
any `TToolButton` now has) and a grey shield where the blocker is off
for the site. Its pop-up (`Browser.BlockerPopup`): the hostname, the
power switch, blocked on the page and since install, domains connected,
the five switches, the zapper, picker, logger and dashboard, and More,
which opens the dynamic filtering grid (`Browser.BlockerGrid`: rows for
the types and every domain the page used, with blocked / allowed counts
and the global and local cells; a cell's left third allows, its middle
noop, its right third blocks, the same again removes the rule) with
Save and Undo for the site's temporary rules. Switches are saved as
they are toggled, as in uBO.

**Element zapper and picker.** `Browser.BlockerPicker`: the engine's
picking mode (`WebView.Engine.Picker.inc`) outlines the element under
the pointer and reports the element pressed with its ancestors; the
zapper hides it at once, the picker lists the site's and generic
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

The procedural filters, scriptlets, HTML filters and redirect resources
are compiled and looked up but not yet applied (the engine's work);
`no-large-media` waits for a response hook and `no-csp-reports` for CSP
reports; blocked frames and images are not collapsed; the grid cannot
scroll past its height and the zapper keeps no history. TODO.md
("Content blocker") lists it all.
