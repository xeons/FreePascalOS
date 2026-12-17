# Web engine: rendering tests and site comparisons

<!-- summary: webrender, the layout tests, webbrowse, comparisons and the audit against Firefox -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). Styling, text and layout are in
[web-layout.md](web-layout.md).

## Tests and webrender

`make web-layout-test` (in `make test`) builds tools/WebLayoutTest on the
host with libcss, libfont, libdrawing and libimage. It lays out the
reference pages of `tools/WebTest/render` (block margins, inline text,
floats, positioning, lists and generated content, flex, grid, tables, replaced
elements and controls, legacy attributes and overflow, painting, inline
SVG with a sprite of symbols and SVG images) and
compares their layout tree dumps with the `.txt` files beside them
(`make web-layout-update` rewrites those; look at the difference and at
the PNGs before committing); checks that incremental restyle and
relayout after DOM changes (classes, inserted and removed elements,
text, display changes, :hover, the viewport size) give the tree a fresh
layout gives and skip clean boxes; hit testing; painting (known pixels:
backgrounds, borders, canvas, z-order, opacity, clipping, scrolling, the
device scale; a damaged rectangle painted alone equal to the full
paint); CSSOM changes restyling (an appended rule indexed at once, a
rule changed in place, a deleted rule, an adopted sheet); transforms
(rotation, scale, skew and a flattened 3D turn by their pixels, hit
testing through them, transformed bounds); animations and transitions
sampled at fixed times of an injected clock (opacity half way and three
quarters, kept at the end, a spinner's quarter turn, a color transition
from the old value through the middle to the new, their end events);
and reports the speed and memory of a 1000 paragraph page (on
the build machine about 30 ms to lay out 8000 nodes, one box per node,
10 display items per paragraph).

`webrender [-w WIDTH] [-h HEIGHT] [-s SCALE] [-f FONTDIR] [-l] [-t]
PAGE.html [OUT.png]` (in /bin, and `make webrender` on the host as
build/tools/webrender with `-f userland/data/fonts`) renders a page to a PNG
(-t: the whole document) or prints its layout tree (-l); stylesheets and
images referred to by relative URLs are read from beside the page.

## webbrowse: real sites on the host

`make webbrowse` (not in `make test`) builds `build/tools/webbrowse`
(tools/WebBrowse): the engine as the browser runs it, on the Linux host.
A `TWebPage` over a network context whose libhttp client connects with
the host's sockets (`WebBrowse.HostNetwork`: getaddrinfo, a non-blocking
connect within the timeout, libtls with `/etc/ssl/certs/ca-certificates.crt`
and session resumption, ALPN h2), the layout resource sink, page
scripting, and the event loop driven like the web view drives it (tasks
in 12 ms slices, a frame every 16 ms: rendering steps, style, layout,
then the viewport painted, which is when url() images are asked for).
It runs until the load event and quiet (no fetch, no url() image, no
ready task, no layout due for `-q` ms) or the timeout:

    webbrowse [-o OUT.png] [-w W] [-h H] [-s SCALE] [-y SCROLL] [--full]
      [--resize WxH] [-l LAYOUT|-] [--dom HTML|-] [-c] [-n] [--live] [-p] [-m]
      [-t SECONDS] [-q MS] [--stall S] [--script-limit MS] [--no-script] [-e JS]
      [--do STEP]... [--hover N] [--profile] [--heap-profile] [--missing FILE]
      [--reads FILE] [-f FONTDIR] [--user-agent NAME] [-v] URL

`-n` prints every request (start, time to the head, total, status,
protocol, destination, bytes, outcome) from a fetch monitor
(`Web.Fetch.Monitors`: the fetcher tells a `TFetchMonitor` when a fetch
starts, responds, fails, ends or is cancelled); `-p` the time in each
phase (`Web.Profiling`: the engine marks HTML parsing, style sheet
parsing, style, box building, layout, painting, script and other tasks;
nested phases are charged their own time only; off unless a program
starts profiling with a fine clock), and what made each frame work
(`WebBrowse.RenderCauses`: nodes from the parser or from scripts,
attributes and text set by scripts, style sheets, images, image
pixels, fonts, frames, animations; per cause the frames that laid out
and painted; before and after the load event, the layouts at frames
and those scripts forced, the paints, how many were whole viewports
and how many viewports of pixels they covered); `-c` console messages; `-m` peak
memory and the page's script heap (now and at the most; with `-v` also
after a collection, by cell class: `TJsHeap.Census`; what compiled code
takes part by part, `CodeCensus`; documents, nodes and decoded image
pixels, `ResourceMemoryReport`); `--heap-profile` samples one
allocation of the page thread per 32 KiB allocated (every large one)
with its stack, forgets it when freed, and at the end sums what is
still live by the function that allocated it and its two callers
(`WebBrowse.HeapProfiler`; its own table takes about 180 MB, so read
memory figures from a run without it); `--script-limit`
sets the slow script limit (to see what a script would do past 10 s);
`--missing FILE` lists every property page scripts looked for on a
platform object (the window, a wrapper, an interface's prototype) and
did not find, with counts and the script place that first looked, and
the errors the engine itself threw (a site's probes for features the
engine lacks; `WebBrowse.MissingProperties`, over the realm's
`MissingPropertyObserver` and `EngineErrorObserver`); `--reads FILE`
lists every property read on platform objects (`PropertyReadObserver`;
reads an inline cache answers are not seen), to compare what a site
looks at with another browser; `--capture PATTERN FILE` writes every
request whose URL contains PATTERN to FILE as JSON. Each entry holds the
time, method, URL, status, request headers, request body and the first
256 KiB of the response, both bodies base64
(`WebBrowse.TrafficCapture`, fed by the network log's monitor and the
fetcher's `FetchBody` hook). It is for diffing a protocol exchange with
another browser's capture, such as a media streamer's POSTed protobufs;
`--user-agent NAME` sends another
spelling of the engine's user agent (`EngineUserAgentVariant` in
`Web.UserAgent`: `standard`, `no-safari` without the trailing Safari
token, `engine` with no compatibility tokens, `gecko-compatible` with
`rv:` and `Gecko/20100101` in place of the WebKit ones; each names
FreePascalOS and libweb and no other browser) to see what sites serve
it (`scripts/compare-sites.py --user-agent NAME` passes it on);
`--hover N` moves the pointer over the page as the web view
does (:hover on the chain under it) and times each move; `--resize`
changes the viewport once quiet; `-e` evaluates script once quiet;
`--do` steps are what a user does then, each once the page is quiet
again (or after 10 s): `eval:JS`, `type:TEXT` (`\n` is Enter; a key
every 60 ms), `key:NAME` (KeyboardEvent codes with `ctrl+`, `shift+`,
`alt+`), `click:SELECTOR`, `wait:MS`, `shot:FILE.png`. Keys and clicks
go through `WebBrowse.Input` the way the web view gives them (keydown,
keypress, `WebView.FieldEditing`, keyup; Enter submits implicitly;
links followed), so a search can be typed, suggested, submitted and a
result clicked on the host:

    webbrowse -c -n --do 'type:free pascal' --do 'shot:typed.png' \
      --do 'key:Enter' --do 'shot:results.png' https://duckduckgo.com/

It sends the browser's user agent (`Web.UserAgent`). A timeout says why
the page never went quiet (a task ready, layout due). A watchdog thread (`WebBrowse.Watchdog`) reports a page thread making no
progress for `--stall` seconds: its phase stack and detail (the script
or sheet being worked on) and its stack, sampled by interrupting it
with SIGUSR1 and walking its frame pointers (`WebBrowse.Sampler`,
x86-64; the tool keeps frame pointers and line information), and ends
the process after a minute more. `--profile` samples that stack every
millisecond while the page thread works and prints the functions it
was in (self) and under (total), symbolized from the line information
and `nm` for the run-time library, and the program's functions with the
run-time library's time they called into charged to them (memory,
strings, exception frames: what a managed local costs).

YouTube's front page (logged out: masthead, guide and "Try searching to
get started", as other browsers show a session without history) runs an
11 MB bundle. It took 19 s of script (15.7 s in one task, stopped by
the slow script watchdog, so the page stayed a skeleton) and 1 GB at
the most once it rendered; the scope lookups by hash, the shared scope
chains restored by name, the freed lazy bodies, the IIFE compiled at
once and the lighter lexer and parser made that 3 s of script (1.1 s
the longest task) and 570 MB (`-m`).

Compared with Firefox (`scripts/compare-sites.py`, the `youtube` and
`youtube-watch` entries, a watch page of a short, old and popular video)
the front page and the watch page differ now mostly in what the engine
honestly cannot do or what YouTube serves differently: no voice search
button (YouTube shows it only with Web Audio, `window.AudioContext`),
the player says "Your browser can't play this video" (no media
playback: HTMLVideoElement's videoWidth/videoHeight are 0, so the player
box is 16:9 rather than the video's 4:3, which also gives the primary
column a larger minimum width at 400 px), and the related videos come in
whatever variant YouTube's experiments give the session (the menu button
under the title and shown on hover, other typography). What it took:
censored calc() results, videoWidth/videoHeight, white space runs in
flex containers, stretched column flex items measured at their width,
form controls without a ratio, centred button content, legacy line
clamping and text-overflow ellipses, shadows and translucent text
blended like other browsers, mask-composite, the filter property,
gradients of one color with two positions and getComputedStyle under
display: none and for pseudo-elements.

On the build machine Wikipedia's Main Page (1280 px) loads in about 1.3
s, most of it network: 30 ms of style, 25 ms of layout, longest frame
about 50 ms; the Pascal article (25000 px tall) about 90 ms of style and
80 ms of layout in all, the longest frame about 90 ms (the first full
style and layout); the Linux article (34000 px, 2 MB of HTML) about 110
ms each. A pointer move over an article costs about 2 ms.

On top of the pointer steps (`WebBrowse.Pointer` over libwebview's
page selection), two steps also take another shape of argument:
`scroll:top` and `scroll:bottom` put the viewport there (a number is
the wheel's DY), and `hover:SELECTOR` moves the pointer to the middle of
the first element matching, scrolled into view (X,Y is a point).
`scrollby:DY` scrolls the viewport itself, `hoverat:X,Y` is
`hover:X,Y`, `back` and `forward` go through the session history.
`--patience MS` is how long a step waits for quiet before it goes on
(10 s); an endless animation alone does not keep a page from being
quiet.

webbrowse reads the system's font configuration beside its font
directory (`userland/data/etc/fonts.conf` for `userland/data/fonts`), so pages get
the families the system gives them (Arial Liberation Sans, Helvetica
Nimbus Sans) rather than the library's built-in DejaVu Sans.

### Comparing common sites with a reference browser

`scripts/compare-sites.py` (not in `make test`: it needs the network)
takes the pages of `scripts/compare-sites.list` (about 27 common pages
that need no login: Wikipedia, search engines, news sites, shops,
project sites) and, for each, at 1280x800 and 400x800:

- renders it with webbrowse (`--webbrowse BINARY`: a copy keeps runs
  apart from builds) and records the load time, console errors, failed
  requests, crashes (a signal, a run-time error, an engine exception
  in the output), hangs (the watchdog, or no end within the time-out
  and a grace) and time-outs;
- renders it with the installed Firefox (`scripts/firefox_reference.py`,
  driven over its Marionette protocol with no extra packages: headless,
  a profile and port per worker, overlay scroll bars so the page gets
  the whole width, the window grown until the viewport is exactly the
  size asked, a narrower viewport than the window allows made by
  narrowing the page's browser element, the page left 3 s after its
  load to settle). The pictures are kept between runs
  (`--refresh-reference` makes them again), so runs before and after a
  change compare against the same pictures;
- scores the difference (Pillow: both pictures in gray, per 16 px block
  the difference of the means and of the contrast; 0 alike, 100 nothing
  alike; also per region of a 3 x 3 grid) and writes a heat map;
- drives the page like a user in webbrowse (the smoke test): marks up
  to six visible links and buttons, three same-site links and the first
  search box with a script, scrolls down to the bottom in steps and back
  up, hovers the marked elements and a grid of points, drags a
  selection, types into the search box, follows each marked link,
  scrolls and hovers there and goes back. A crash or hang fails it.

Everything goes into the folder given with `--out` (outside the
repository, or under its ignored `build/`: nothing it fetched is
committed): the pictures, the logs,
`results.json`, and `report.txt` / `report.html` with the pages by
score (`--baseline OLD/results.json` puts the earlier scores beside
them). Problems found are reduced to small cases in the host tests
(tools/WebTest/render, WebLayoutTest, WebScriptTest, WebLoadTest,
JavaScriptTest).

The `pokemon*` entries do not compare like with like: Imperva, in front
of pokemon.com, answers the engine's own user agent with its challenge
page (an iframe holding hCaptcha's checkbox) while Firefox gets the
site, and passing the challenge is left to a person. What could be
compared was the challenge page itself (rendered from a copy in both
browsers) and hCaptcha's demo (`hcaptcha-demo`); that found the
checkbox label sitting low (inline-block baselines through tables), the
widget not centred (fit-content widths) and hCaptcha's z-index
rejected. The reference viewport is sized again once the page has
settled: a notification bar Firefox brought up for some pages took 59
px of its height.

`scripts/qemu-browser-smoke.py ESP SYSTEM-DISK OUT [NAME ...]` does the
user's part with the real browser: it boots the system under QEMU (KVM
with `ACCEL=kvm`), waits for the network, starts the display server,
and for each page opens `/app/browser/browser` on it, scrolls with the
wheel, moves the tablet over a grid of points, drags a selection,
clicks three points and goes back with Alt+Left, then checks the
browser still runs and nothing panicked; it keeps a screen dump of each
page after loading and after the steps.

### Rendering audit against Firefox

An audit of layout, text and painting (December 2026) ran compare-sites
over the whole list at both sizes, studied the worst pages, measured
Firefox where a difference pointed at an algorithm (element rectangles
and line boxes read over Marionette, for the reference pages too: the
pages of tools/WebTest/render, with the generic families named, give
each element's `getBoundingClientRect` in both browsers), and read how
Gecko's layout does it (its source read for behaviour only; the CSS
specifications decide). The categories, largest first:

1. **Text metrics** (affects every page). Normal line heights were
   hhea's metrics unrounded where Firefox rounds them to whole pixels
   and takes the Windows metrics when they reach further: 16 px
   Helvetica (Nimbus Sans) lines were 19.2 px against 22, DejaVu Sans
   18.62 against 19, so long pages drifted by a line every few screens
   (cnn-lite's list, Hacker News, Wikipedia). Fixed (see "Text"). On
   the reference pages, elements matching Firefox within a pixel went
   from 36% to 83% (443 of 533). The rest of the text differences
   are fonts: Firefox here has Noto Sans for sans-serif and Cantarell
   for system-ui where the engine has Liberation Sans and DejaVu Sans
   (not engine bugs: different widths wrap lines differently).
2. **Pages that are not the same page** (score without meaning):
   Stack Overflow (Cloudflare's challenge), eBay (an error page served
   to the engine), pokemon.com (Imperva's challenge), Reddit (a random
   feed), banners shown to one browser only (Wikipedia's fundraising,
   archive.org's donation), BBC News (an advertisement).
3. **Resources not found**: url() in a style sheet resolved against
   the document, not the sheet, so every image under a site's CSS
   folder was missing (weather.gov's icons, lazarus-ide.org's header).
   Fixed.
4. **Floats**: a float met after content on a line always went below
   the line; Gecko's line layout (and CSS 2.2 9.5.1) puts it beside the
   line when it fits. DuckDuckGo's result filters stacked instead of
   standing in a row. Fixed. WPT: CSS2/floats and floats-clear.
   Margins: an empty block whose margins collapse through it was placed
   below its bottom margin too, not as if it had a bottom border (CSS
   2.2 8.3.1). Fixed.
5. **Dynamic restyling**: a box built from a style that was then put
   back (jQuery's measuring of hidden elements) was kept when the final
   style differed only in painting from the one before, leaving an
   absolutely positioned slideshow over python.org. Fixed.
6. **Replaced sizing**: an `<svg>` with a viewBox alone was 150 px
   square instead of filling its box at its ratio (Google's apps
   button; Gecko's SVGOuterSVGFrame has no natural size there). Fixed.
   WPT css-sizing/aspect-ratio has 138 failing tests left.
7. **Tables**: extra width went to fixed-width columns as well as
   auto ones (Gecko's BasicTableLayoutStrategy gives it to auto columns
   first). Fixed. Then the widths between the columns' minimum and
   maximum: ours interpolated every column at once, where Gecko moves
   percentage columns, then fixed, then auto ones in stages, and
   percentage columns were not seen at all; now shared in stages too
   (see "Boxes and layout"), and test tables of percentage, fixed,
   auto and spanning cells measure as in Firefox to the tenth of a
   pixel. WPT css-tables went from 172 to 197 of 315 tests passing
   (reftests 114 to 122 of 172).
8. **Form controls**: intrinsic sizes of text inputs, selects,
   textareas, meters and progress bars differed from Firefox's by up to
   40 px (reference page replaced-forms), and a details element without
   a summary showed nothing where HTML gives it a "Details" summary.
   Fixed: a text field or textarea is its columns of a character the
   font's average width (OS/2) or its zero's, whichever is wider,
   rounded up to a pixel, plus for proportional fonts a slop of the
   widest advance (at most two characters) less 4 px, as Gecko's text
   control frame measures (20, 5 and 1 columns of Liberation Sans at
   13.333 and 20 px: Firefox's widths exactly); buttons have 4 px
   padding, a submit button says "Submit Query", check boxes and radio
   buttons are 14 px with Firefox's margins, meters 5em by 1em,
   progress bars 10em by 1em, ranges 12em by 1.3em, colour inputs 64 by
   32, selects a 2 px border and 4 px padding, textareas monospace; a
   details element without a summary gets an anonymous one with the
   disclosure triangle and "Details". Left: a select is as wide as its
   selected option, not its widest, its arrow narrower than Firefox's
   18 px; list box selects (multiple, size) are one line; textareas
   lack Firefox's scroll bar allowance; file and date inputs.
   Legacy sizes: `<font size>` matched Firefox already (1 to 7 and
   the relative steps); `<hr size>` did not. Firefox makes a shaded
   rule size pixels tall between its inset borders (1: one solid
   line), and a solid one (noshade or color) its size in borders, half
   above and half below, with no background. Fixed, to the pixel.
9. **Missing features**, by WPT failures (tools/WptRun/expectations):
   css-grid 1297 (grid-lanes 809, abspos 122, alignment 118, subgrid
   75), css-text 1186 (white-space 359, i18n 147, text-transform 90),
   css-overflow 533 (line-clamp 309), css-flexbox 413, css-sizing 393,
   css-inline 299 (text-box-trim 164), css-backgrounds 278,
   css-position 137, CSS2 positioning 129, text 123, normal-flow 119,
   borders 113, css-writing-modes 106, css-display 105. The sites in the
   list touch few of these: none of their large differences came from
   grid or writing modes.
10. **Media**: YouTube's player cannot play (the picture is the player's
    error), and its box takes 16:9 where Firefox's poster leaves 4:3.

Scores before and after the fixes (1280 / 400 wide, the same Firefox
pictures): python.org 19.5 / 3.2 to 7.2 / 3.1, cnn-lite 10.1 / 10.7 to
2.3 / 6.2, weather.gov 5.2 / 7.4 to 0.8 / 1.2, DuckDuckGo results 400
wide 11.0 to 2.6, lazarus-ide.org 10.0 / 11.5 to 7.7 / 8.9, Google 400
wide 10.2 to 9.0. Pages that got worse changed themselves since the
reference pictures (Wikipedia now shows the engine its fundraising
banner, Apple another set of hero pictures, MDN another advertisement),
except freepascal.org: Firefox here skips "Arial Narrow" in its headings'
families and takes Arial (Liberation Sans) where our font configuration
gives Nimbus Sans Narrow, whose Windows metrics now make taller lines
(a font matching difference, not the metrics).

WPT over the areas these touch (CSS2 floats, floats-clear, linebox,
margin-padding-clear, normal-flow, css-tables, css-sizing/aspect-ratio:
2634 tests) went to 58 more passing: floats placement, the inline
formatting context tests, table intrinsic sizes, aspect-ratio intrinsic
sizes. Two tests now fail by
a pixel (CSS2 margin-em-inherit-001 and padding-em-inherit-001): their
reference assumes a serif font's line height; with Liberation Serif
Firefox gives the same 205 px as the engine, which was half a pixel off
before.

Structural differences from Gecko found on the way: Gecko places a float
while it lays out the line (nsLineLayout tries it against the line's
remaining width and pushes it below otherwise), which ours now does
too, but ours still rescans a line after floats move it; Gecko's font
metrics come rounded from the font backend and its line heights are
whole pixels, ours were exact (now rounded the same way); Gecko keeps
style changes as hints per frame from the old and new style contexts,
ours compares styles per element and, since this audit, against the
style the box was built from; Gecko's table strategy works in guesses
(minimum, minimum with percentages, with fixed widths, preferred) and
distributes between whichever two the width falls between.

A fieldset's rendered legend (`Web.Layout.Fieldset`: the first legend
child that is not floated or absolutely positioned) is out of the flow:
it is sized to its content in the fieldset's content width, placed at
the content box's left over the top border (centred on a border thicker
than it; its align attribute, auto inline margins or an rtl fieldset
centre it or put it at the right), and a legend taller than the border grows the fieldset's top
padding by the difference. The painter draws the fieldset's background
and border from the legend's middle, the border clipped out across the
legend's margin box (`PaintFieldsetDecorations`). Measured against
Firefox with getBoundingClientRect, the boxes match to the pixel.
