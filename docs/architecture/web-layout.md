# Web engine: style, layout and painting

<!-- summary: Web.Style, Web.Text, layout, painting, canvas, webrender, webbrowse -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Styling (Web.Style)

libweb styles its DOM with libcss. libweb's atoms cannot be libcss's
(libweb's table starts with the HTML names as constants, libcss's with
its keywords in enum order), so `Web.Style.Atoms` maps each libweb atom
once to the libcss atom of the same name, in an array indexed by the
libweb atom; `TDomElementAdapter` (`Web.Style.Adapter`) then answers the
selector matcher with array reads (local names, namespaces, attribute
names) and the id and class atoms kept in the node's data (made again
when the attribute changes), and allocates nothing per element. The states
of the dynamic pseudo-classes come from the node's data (set by the web
view: hover, focus, active ...) plus those the document gives (links,
disabled/enabled/checked controls, required, read-only, placeholder
shown, open details).

Each styled node has a small record in its `LayoutData` slot
(`Web.Style.NodeData`): its computed style and those of its ::before,
::after and ::marker, its parsed style attribute and presentational
hints, its id and class atoms, its states, dirty bits and its first box. The record
is freed when the node leaves the document.

`TDocumentStyler` (`Web.Style.Resolver`) owns the `TCssStyleEngine`: it
keeps the engine's sheets in step with the document's
(`Web.Style.Sheets`: libcss's HTML user agent sheet, the engine's own
additions for form controls and `center` in `Web.Style.UserAgent`, the
user sheets and then the author sheets in tree order: each `<style>`
parsed here and kept with its text, each `<link rel=stylesheet>`'s sheet
from the document's resources; media attributes become the sheets'
media lists, alternate sheets do not apply; a sheet arriving or going
makes the layout due, `SheetsDirty`, so a page whose only change is a
late sheet restyles). Presentational hints
(`Web.Style.Hints`) follow the HTML Standard's rendering section with
its rules for dimension and legacy color values: body's bgcolor, text,
background and margins; table's width, height, bgcolor, border,
cellspacing and align; cells' width, height, nowrap, align, valign and
the table's cellpadding and border; align on p, div, headings and
captions; img/object/embed/iframe/video/canvas width, height, align,
border, hspace, vspace; hr's width, size, color, noshade and align;
font's color, face and size; list types; ol start and li value as the
list-item counter; br clear. SVG elements take their presentation
attributes (libsvg's list) as hints, the outermost `<svg>` also its
width and height (a bare number in pixels), which size its box.

Styling walks the tree top-down with the engine's ancestor bloom filter
(PushAncestor/PopAncestor), visiting only subtrees whose dirty bits say
something changed. The styler is a document observer: an inserted
subtree is marked for styling with its new siblings (structural
selectors), an attribute change restyles what the selectors naming the
classes added or removed, the old and new id or the attribute reach
(`Web.Style.AttributeChanges` over the engine's name dependencies: the
element, its subtree, its later siblings; attributes the adapter turns
into states or reads up the tree, such as href, disabled, lang and dir,
and changes in or around shadow trees restyle the element's subtree and
siblings), a style attribute change only the element, and
`<style>`/`<link>` changes mark the sheets dirty. Sheets added and rules
appended from script restyle only the elements whose id, class or type
(or :root) their selectors' subjects name (`Web.Style.SheetChanges`);
removals, imports, other at-rules and subjects naming none of these
restyle everything. An element declaring variables keeps its old custom
property set when the new one is equal, so its children's sets and the
substitution cache stay valid and an equal set does not restyle the
children. :dir() matches the HTML directionality
(`Web.Dom.Directionality`): dir=auto and bdi take the first strong
character of their text (a text control's value, a slot's assigned
nodes), and an element without a valid dir its parent's or, at the top
of a shadow tree, its host's; once a selector asked for a direction, a
text or child change restyles the auto-directional elements whose text
it is part of. A change of states
(:hover, :focus, :active ...) restyles only what the selectors reading
those states can reach (libcss's `Css.StateInvalidation`, built with the
rule index: each compound with a state pseudo-class, keyed by its type,
id and classes, as the subject - the element -, left of a descendant or
child combinator - its subtree - or of a sibling combinator - its later
siblings' subtrees; one inside :is()/:where() keyed by its alternatives,
one inside :has() restyles all of them). Moving the pointer changes
:hover on a chain of ancestors, which used to restyle whole subtrees (16
ms a move over a Wikipedia article on the build machine, 2 ms now).
Pseudo-elements are matched with the ancestor filter too. After restyling an
element it compares old and new styles struct by struct (structs are
interned, so pointers compare) and reports the kind of change to the
layout: boxes (display, position, float, generated content, lists),
layout, or paint (the boxes then take the new styles and nothing is laid
out again); a changed inherited group restyles the children. A struct
made again with the same values (an animated style copies the structs it
changes, uninterned) is compared value by value and is no change. In
the box group, a transform, translate, rotate or scale change is a move
(layout keeps only a translating transform, as the box's offset; a
change that leaves that offset alone, such as a spinner's rotation, is
painting only), transform-origin, perspective, backface-visibility and
scroll-behavior are paint changes, and a transform appearing or going
is a layout change (it makes the box a containing block). An element
styled while out of the document (getComputedStyle before it is
inserted) keeps node data; an attribute change then marks what was read
from its attributes (style attribute, classes, id, hints) to be read
again, since nothing styles it until it is inserted (a countdown widget
set its numbers' style after reading one, and they kept the first).

**Animations and transitions** (`Web.Style.Animations`, libcss's
`Css.Interpolation`, `Css.Easing`, `Css.TransformMatrices`). The styler
hands each element's cascaded style to `TStyleAnimations.Animate`,
which keeps the element's CSS animations (animation-name and the other
animation properties, each name's @keyframes rule; duration, delay,
iteration count, direction, fill mode, play state, easing) and its
transitions (started when a transitioned property's cascaded value
changes, from the value shown at that moment; a new change cancels and
replaces one), and returns the style to show: the cascaded style with
the animated values over it (only the structs that change are copied).
Keyframe values are computed from each keyframe's block alone under the
parent's style (`TCssStyleEngine.ComputeBlockStyle`); missing 0% and
100% frames are the cascaded value. Values interpolate by the
property table's animation type: numbers, integers, lengths and
percentages (mixed ones as length-percentages), colors in
premultiplied sRGB, visibility, font weights, transforms (function by
function when the lists match, none as the other list's identity
functions, otherwise through 2D matrix decomposition); anything else
flips half way. Transitions win over animations. An element that is
not displayed (`display: none`, its style or an ancestor's: it gets no
style of its own changed then) runs no animation or transition: those it
had are cancelled with animationcancel and transitioncancel events (CSS
Animations 1, 4.2; CSS Transitions 1, 3), and a spinner hidden in a
closed menu no longer costs a restyle and a repaint each frame. While an element has
effects its cascaded style is kept in its node data (`BaseStyle`); each
frame the owner calls `TDocumentLayout.AdvanceAnimations`, which marks
the elements with running effects `ndAnimationDirty`, and the styler
makes their styles again from the kept base without cascading. Time
is the layout's animation clock (`SetAnimationClock`; GetTickCount64 by
default; the tests set fixed times). Events (animationstart, end,
iteration, cancel; transitionrun, start, end, cancel) are collected
while styling and queued by the owner as tasks
(`Web.Layout.AnimationEvents`: AnimationEvent and TransitionEvent,
bubbling, at elements still in the document). The web view and
webbrowse advance animations and queue their events every frame, and
the view asks for frames while any runs. A frame's document has a
layout of its own (its `TFrameView`) that nothing else advances: the
top-level layout's `AdvanceAnimations` and `AnimationsRunning` take in
its frames' (`TEmbeddedContent.AdvanceAnimations`, `AnimationsRunning`,
down through nested frames), and `FramesQueueAnimationEvents` queues
their events at their own documents. Before that a transition in an
iframe stayed at its start: hCaptcha's challenge (in a frame) showed no
selection on a clicked tile (its badge fades in, its image shrinks) and,
where the widget itself is in a frame (Imperva's challenge page),
its challenge fading in stayed translucent.

**Shadow trees in styling** (libcss's `Css.TreeScopes`,
`Css.SelectorMatching`, `Css.StyleEngine`; `Web.Style.Resolver`). Each
shadow root has a style scope (`TCssTreeScope`: its `<style>` and
`<link>` sheets in tree order, then its adoptedStyleSheets, indexed on
their own, collected again when sheets may have changed). An element of
a shadow tree is matched against its scope's rules and the user
agent's, never the document's author rules; its host against the
scope's `:host`, `:host()` and `:host-context()` rules (the host is
featureless there: nothing else matches it and nothing above it is
seen; the matcher's `ShadowHost`); an assigned element against the
`::slotted()` rules of each slot it is assigned to, through nested
slots; a part against the outer tree's `::part()` rules; `:state()`
against a custom element's states. The cascade's context compares the
shadow nesting of the trees declarations come from (for normal ones the
outer wins, for important ones the inner). Elements in shadow trees do
not share styles. The styler walks the flat tree (slots are display:
contents in the user agent sheet), marks style and boxes dirty along
flat tree parents, restyles a host and its shadow tree when the scope's
sheets change, and restyles conservatively for state changes inside
shadow trees (their rules are not in the engine's state dependencies).
The box tree is built from the flat tree, so a host's unassigned
children are not rendered and a slot shows its assigned nodes or else
its fallback.

## Text (Web.Text)

`Web.Text.Fonts` lists the faces under the font directory (/lib/fonts;
the host tools point it at userland/data/fonts): a subdirectory per family
("liberation-sans" is "Liberation Sans"), each .ttf, .otf or .ttc file a
face (a collection's first), weight and slant from its header
(`Font.Summaries`, a few hundred bytes read), so a face's file is read
only when it is chosen. It is mapped read-only and shared
(`Web.Text.FontFiles`; read into the heap only where mapping fails):
the fallback CJK collection and colour emoji were 50 MB of each content
process's heap on a page showing a few such characters, and mapped
pages are the file cache's, shared by every process and outside the
commit limit (`LoadTrueTypeFontOver`: libfont's tables read through a
pointer, `TFontTable.Data`). Matching walks the font-family list: an
installed family by its name, else what the system's font configuration
(/etc/fonts.conf, see "Fonts" under libfont) says stands for the name:
sans-serif, Arial and Helvetica are Liberation Sans (Arial's metrics),
serif and Times New Roman Liberation Serif, monospace and Courier New
Liberation Mono, Palatino P052 and the other PostScript names their URW
stand-ins, system-ui and -apple-system the interface's DejaVu Sans,
emoji Noto Color Emoji. The face nearest the weight and slant is picked
by the headers and read. A character the face lacks walks the
configured chain for its script (Noto Sans CJK for Han and kana, Noto
Sans Arabic, ..., Noto Color Emoji for emoji) and then the default
chain, each family read only when reached, so mixed text draws every
character (remembered per font and in the library). U+FE0F after a
character asks for the emoji family; any variation selector picks the
face's variation glyph (cmap format 14); selectors and zero-width
joiners take no room (emoji sequences joined by U+200D draw one after
another: there are no ligatures). Colour glyphs paint in their own
colours (`Font.GlyphDrawing`); libweb sets libfont's PNG decoder to
libimage's (`Image.PictureColors`).

A web font face keeps to its `unicode-range` (`Web.Text.UnicodeRanges`):
a family loaded in subsets (latin, latin-ext, cyrillic ...) leads with
the subset for Latin text and draws any other character with the subset
that has it; a character no face of the family has comes from the
default (proportional) family first, then any face that has it.

`TTextFont` (`Web.Text.FontInstances`) is a face at a CSS pixel size,
one per font style struct. Layout measures with the faces' unhinted
advances and kerning scaled exactly, in CSS pixels, so a text has the
same width at every device scale; painting renders glyphs at the device
pixel size from libfont's glyph cache and places them where layout
measured them. Measurements are cached per (font, string) in one hash
table (cleared when full). A font's ascent, descent and line gap (what
`line-height: normal` and each inline box's half leading come from) are
in whole pixels, as Gecko's FreeType metrics have them on Linux (checked
against Firefox for nine fonts at 9 to 48 px, 184 of 186 sizes alike):
a font with OS/2's USE_TYPO_METRICS gets its typographic ascent and
descent, rounded; one whose Windows ascent or descent reaches past hhea's
(Nimbus Sans, the URW fonts, Source Sans 3) the larger, rounded; others
hhea's rounded up, as hinted rasterizers do. The gap is what the font's
own line height (typographic or hhea, with its gap), rounded, leaves
beyond them, half of it above the baseline, so a baseline can fall on a
half pixel as in Firefox (Noto Sans at 18 px: 25 px lines, baseline at
19.5). Unrounded hhea metrics made 16 px Helvetica lines 19.2 px tall
where Firefox has 22, and every line of DejaVu Sans 18.62 instead of 19.
Bold without a bold face is drawn twice, one
device pixel apart; italic or oblique without such a face is drawn
sheared (a synthetic oblique). `Web.Text.Breaking` has UTF-8 stepping,
text-transform (ASCII, Latin-1, Latin Extended-A, Greek, Cyrillic) and
line break opportunities (a simplified UAX #14: after spaces, U+200B and
hyphens between letters, around ideographs, never before closing
punctuation; word-break break-all and keep-all, line-break anywhere,
no-break spaces).

## Boxes and layout (Web.Layout)

`Web.Layout.TreeBuilder` makes the box tree (`Web.Layout.Boxes`): one box
per element that generates one (display's outer and inner types: block
containers, inline boxes, inline-blocks, flex, grid, the table boxes,
list items with ::marker boxes; replaced boxes for img, video, canvas,
iframe, embed, object, inline svg and the controls the engine draws), one per text
node (not per word or line), ::before/::after with generated text,
`display: contents` giving its children to its parent, `display: none`
nothing. CSS's anonymous boxes: block containers with both block and
inline children wrap inline runs in anonymous blocks (a run of
collapsible white space alone is dropped); flex items are blockified and
text runs among them wrapped (a run that is only white space is dropped
whatever white-space says, as CSS Flexbox 4 has it: an indented row under
white-space: pre made blank items of whole lines on YouTube's view
count); missing table rows, row groups and cells are made.
`display: -webkit-box` is a flexbox (a column when `-webkit-box-orient`
is vertical), except with a vertical orientation and a
`-webkit-line-clamp`: then it is a block container, as in other
browsers (below). A block inside an inline box stays there and gets lines of its
own (no inline splitting). `Web.Layout.Counters` applies
counter-reset/set/increment and the list-item counter with CSS Lists 3
scoping in one walk and writes the generated text: strings, counter(),
counters(), attr(), quotes (and the quotes property), markers from
::marker content or list-style-type (the predefined counter styles lists
use) with their suffixes.

A box's border box position is relative to its nearest ancestor that is
not an inline box, in CSS pixels as singles; inline boxes are drawn from
fragments. Each box keeps its used margins, borders and padding, its
collapsing margins as seen from outside, its baselines, its scroll state
and its min/max-content widths (forgotten when it changes). Inline
content is two arrays on the block container: line boxes and fragments
(a byte range of a text box's text, an atomic inline, or an inline box's
part on one line); consecutive text of one box on a line is one
fragment.

`TDocumentLayout` (`Web.Layout.Document`) brings everything up to date:
restyle, rebuild the box children of the elements whose boxes changed
(boxes of untouched subtrees are moved over, not rebuilt), counters,
layout, fixed boxes, scroll extents. `LayoutBox` (`Web.Layout.Dispatch`)
lays out one box for an input (`Web.Layout.Context`: containing block
size, width mode stretch/shrink-to-fit/fixed, the formatting context's
floats and the box's offset in it, the lists absolutely positioned and
fixed boxes go to); a clean box laid out before for the same input whose
layout did not depend on outside floats or containing blocks is skipped,
so relayout after a change touches the changed part and what depends on
its size. A box whose layout put floats into a formatting context outside
it (`bfHasEscapingFloats`: a float in a block that does not contain it)
is never skipped: the context is made anew on every layout, and a skipped
box would leave its floats out of it, so the boxes after it would not
flow around them (4chan's posts were laid over their thumbnails once an
icon in them loaded). A block inside an inline box (block-in-inline)
looks for the floats from its margin edge, as in block flow. Its margins
collapse as in block flow (`LayOutBlockInInline`): with the bottom margin
of a block-in-inline just before it when no line came between, and the
first one's top and the last one's bottom out of the container when the
container's own could collapse with a child's (`TInlineEdgeMargins`,
joined into the container's struts in `LayoutBlockFlow`). A relatively
positioned inline box is moved when painted: its offset is computed after
the lines, it is a layer whose fragments (and those of the non-layer
inline boxes and text in it) are painted from its container's lines with
the offset, not with the flow (`PaintInlineLayerFragments`), and its
client rectangles move too; they also include the blocks inside it.

Script reading geometry in a loop (offsetHeight, getBoundingClientRect,
getComputedStyle after each change: layout thrashing) makes a layout per
read, so each must cost what the change touched, not the page:

- A skipped box gives back the edges its layout left (`LaidOutMargin` and
  friends): flex and grid resolve their items' edges for another width
  before laying them out.
- Flex and grid containers lay their items out to measure them (a grid
  item at its column width before the rows are sized, a row flex item
  before its line's cross size is known, a column item for its base
  size), then once more for the size they settle on. `MeasureBox`
  (`Web.Layout.Dispatch`) keeps the measured size, baseline and edges
  with the input (`bfMeasured`, forgotten by `MarkNeedsLayout` on the box
  or below), as Gecko keeps a flex item's block axis measurement; the
  final layout is skipped when it is the one the box had. Before, every
  item of a container was laid out twice whenever anything in the
  container changed (a 2000-card grid: 23 ms per forced layout, now 1).
- The layout that measured an item stands as its final layout when the
  final one asks for the same width and the height it measured
  (`MeasuringLayoutStands`, `bfLaidOutToMeasure`), unless the box's
  layout reads the given height (a grid, a flex container with a
  min-height or max-height, children sized by percentages of it:
  `bfChildrenUseHeight`), as Gecko skips a flex item's final reflow when
  its measuring reflow had the size. The input key compares the
  containing block's height only for boxes whose own size reads it
  (`OwnSizeUsesContainingHeight`). Nested flex boxes used to be laid out
  twice per level, so 2^depth times at the bottom: an online shop's
  product page nests twenty in its reviews widget, 64 million box
  layouts and 54 s for its first layout, now 49 thousand and 0.18 s.
- An absolutely positioned box escaping a skipped box (a visually hidden
  label inside nested flex boxes) is handed on to its containing block
  again (`EscapingPositioned`, `EscapingFixed`, kept from the last
  layout) instead of making every box above it be laid out again.
- A style change that differs only in sizes, offsets, margins, padding,
  borders, flex or grid properties (and painting) keeps the box's
  children and lays the box out again; a box moved over to a rebuilt
  parent stays dirty if it was, and keeps its measured size. A flex or
  grid box building its children again takes back its items' boxes
  (boxes are otherwise not moved to or from those parents: their
  children are blockified and wrapped for them).
  The change is measured against the style the box was made from, not
  only the element's previous style: a box built from a passing style
  (jQuery measures a hidden element as `position: absolute; display:
  block`, then puts its style back) is replaced when the style it ends
  with differs in more than painting, so python.org's slideshow no
  longer kept an absolutely positioned box that covered the page.
- Text and children changed inside a `display: none` subtree change no
  boxes.
- Scrollable overflow (`Web.Layout.Overflow`): each box keeps the right
  and bottom edges its descendants reach; a box laid out is marked
  (`bfOverflowDirty`, its ancestors `bfChildOverflowDirty`) and only
  those find theirs again, bottom-up from their children's, as Gecko
  stores overflow areas on frames. Scroll containers inside fixed boxes
  and `overflow: clip` boxes get their scroll sizes too.
- Counters and generated text pass by subtrees that neither have
  generated text nor touch a counter (`bfCounterFree`).
- An image arriving updates its own element's box
  (`ChangedImageElement`), not a walk of the document.
- Nothing is left marked after a layout: fixed boxes are laid out after
  the viewport, and a mark made inside one (a block moved below floats,
  a cell grown to its row) used to stay on the boxes above it, so every
  later geometry read laid the page out again (a fixed flex header made
  a read loop lay out 800 times instead of 10). The marks above fixed
  boxes are cleared once they are laid out.
- getComputedStyle brings only the styles up to date unless it reads a
  used width or height (`TDocumentLayout.UpdateStyles`). An element with
  no style of its own (in a display: none subtree, a frame not shown) is
  resolved from its styled ancestor down for script; the styler keeps
  the last 64 such styles (`TDocumentStyler.CachedScriptStyle`) while
  nothing changed: every notification it hears and every restyle bumps
  a stamp. Amazon's product page read them in animation frames, a fifth
  of its script time spent resolving the same styles again.

- Block formatting (`Web.Layout.Block`, CSS 2.2 9.4.1, 10.3.3, 10.6.3,
  8.3.1): widths with auto margins (also of block-level tables and
  replaced boxes, whose width comes from their content, in block flow and
  inside an inline box: `PlaceSizedBlock`), min/max, box-sizing and percentages;
  margin collapsing between siblings, through parents' tops and bottoms
  and through empty blocks, positive and negative; clearance; floats
  (`Web.Layout.Floats`, CSS 2.2 9.5.1) and formatting context roots
  placed beside them; children whose position differs from the guess
  are laid out again when floats could matter; a formatting context
  root's height includes its floats; outside list markers beside the
  first line.
- Inline formatting (`Web.Layout.InlineItems`, `Web.Layout.Inline`): white
  space processing across box boundaries (normal, nowrap, pre, pre-wrap,
  pre-line, break-spaces, tabs), text-transform, letter- and
  word-spacing, greedy line breaking at the break opportunities with
  overflow-wrap/word-break splitting, hanging and dropped collapsible
  spaces, text-indent, text-align (start, end, left, right, center,
  justify, text-align-last, the -webkit- ones HTML's align maps to),
  line heights from each inline box's ascent, descent and half leading
  (in quirks and limited-quirks mode the line height calculation quirk:
  an inline box, the root inline box too, with no vertical border or
  padding counts only once it has text of its own or a forced break on
  the line, so an image alone on a line gets no room below its
  baseline) with vertical-align (baseline, sub, super, text-top, text-bottom,
  middle, lengths, percentages; top and bottom for atomic inlines),
  floats beside or below lines (a float met after content on the line
  goes beside it when its margin box fits in what the line leaves,
  trailing spaces not counted, and no float before it went below: CSS
  2.2 9.5.1 and Gecko's line layout; it used to go below the line
  always), lines moved below floats too narrow for
  them, static positions, empty lines after forced breaks (also when inline
  boxes end right after the break: `a<br><br></span><span>b`). A line scanned
  again (moved down past the floats, or broken before a float it had
  passed) does not place its floats a second time: the line state keeps
  the index up to which they are placed. Placing them again once made a
  line that did not fit beside its own float move down for ever, which
  froze the browser on www.wikipedia.org's fundraising banner (reference
  page `floats-wider-than-room`).
- Ellipses (`Web.Layout.LineClamp`, CSS Overflow 4): `text-overflow:
  ellipsis` (its end side) on a block container whose overflow clips
  gives each line that runs past the content box an ellipsis, hiding the
  characters (cut at character boundaries) and atomic inlines it needs
  room for (fragments marked `Clipped`); legacy line clamping
  (`-webkit-line-clamp: N` on a vertical `-webkit-box`) drops the lines
  after the Nth, makes the box as tall as N lines and ends the last with
  an ellipsis. The ellipses are kept in the inline content and painted
  in the container's font and colour (a text run with text of its own);
  the layout dump shows them (`ellipsis at x ... baseline ...`).
- Intrinsic sizes (`Web.Layout.Sizing`): min-content and max-content of
  inline content, block children, flex containers, tables and replaced
  boxes; shrink-to-fit. `width: min-content`, `max-content` and
  `fit-content` (the `-moz-` and `-webkit-` spellings too) size blocks,
  shrink-to-fit boxes and absolutely positioned boxes
  (`ContentKeywordWidth`; fit-content in the room the margins, or the
  insets, leave), so auto margins centre a fit-content box. An
  inline-block's baseline is its last line's, found through block
  children but not through a block-level table (as other browsers: an
  inline-block holding only a table sits on its bottom edge, which
  centres hCaptcha's checkbox label).
- Positioning (`Web.Layout.Positioned`, CSS 2.2 10.3.7, 10.6.4):
  relative offsets, absolute boxes against the padding box of the
  nearest positioned block (left/right/width and top/bottom/height
  constraints, static positions, auto margins centering), fixed boxes
  against the viewport; sticky boxes are laid out as relative ones
  without offsets and moved when painted (below).
- Replaced elements (`Web.Layout.Replaced`): intrinsic sizes from the
  image (or 300x150, or the controls' font-based sizes), the ratio kept
  when one side or a min/max applies; object-fit and object-position
  when painting. Only images have a ratio: a form control's width and
  height are independent (a text field 100% wide keeps one line's
  height; it was scaled to 61 px in YouTube's search box), and a text
  field's line is its line-height when one is given.
- Buttons (`<button>`, `<select>` and the button-like inputs) centre
  their content in a taller box (HTML's button layout), with
  `ShiftLayoutContents` (`Web.Layout.Boxes`), which table cells'
  vertical-align uses too.
- Flexbox (`Web.Layout.Flex`, CSS Flexbox 1 section 9): flex base sizes,
  automatic minimum sizes, lines, the flexible length resolution loop
  with freezing, cross sizes, align-content, stretch, auto margins,
  justify-content, align-items/align-self with baselines, gaps, order,
  reversed directions and wrap-reverse. A single-line column measures a
  stretched auto-width item at the stretched width, not fit-content (CSS
  Flexbox 9.4 and 9.8 make that cross size definite): YouTube's list of
  video thumbnails (a row of a 62.5% wide link holding a 56.25%
  padding-top box, inside a column) measured each row at its fit-content
  width, where the thumbnail was nothing, and fixed it at that height.
- Grid (`Web.Layout.Grid`, CSS Grid 1 in its basic form): explicit
  tracks from grid-template-columns/rows (lengths, percentages, fr,
  auto, min-content, max-content, minmax(), fit-content(), repeat() with
  counts and auto-fill/auto-fit) and grid-template-areas; calc(), min(),
  max() and clamp() with a percentage are lengths of the container's
  size (auto while it is indefinite, as a plain percentage; they were
  all auto, sized by their content: cnn.com's "minmax(0, 1fr)
  max(340px, 33.33% - 12px)" gave the side column the whole width and
  the 1fr column none, so its headlines lay on top of each other);
  placement by
  line numbers (negative from the end), spans and area names, the rest
  by the sparse auto-placement cursor in row or column flow; implicit
  tracks from grid-auto-rows/columns; track sizing (fixed, intrinsic
  from the items' min/max-content contributions with spanning items
  spread, growth to the limits, fr sharing with the minimum kept, auto
  tracks stretched); columns first, rows from the items laid out at
  their widths; justify/align-self and -items (stretch, start, center,
  end), justify/align-content, gaps.
- Tables (`Web.Layout.Table`): grid with colspan/rowspan, header
  groups first and footers last, row heights, cells stretched to their
  rows with vertical-align, border-spacing, captions above or below the
  grid. The automatic layout's columns (`Web.Layout.TableColumns`)
  work as browsers agree: each column has a minimum, a preferred width
  (a fixed cell or column width replaces the content's), whether a
  fixed width was given and a percentage; spanning cells come after,
  the narrow spans first, sharing what they need the way the table
  shares its width; percentages are cut to 100% in column order. A
  width is shared in stages (every column at its minimum; percentage
  columns at their share; fixed columns at theirs; every column at its
  preferred width) and a width between two stages moves only the
  columns that change between them, in proportion to what they gain;
  past the last stage the extra goes to auto columns first, then empty
  auto columns, fixed ones, percentage ones. A table of auto width
  takes the preferred width percentages imply (a 25% column of 100 px
  needs a 400 px table; 100% with other content takes all the room).
  Columns no cell starts in and no column element sizes take no border
  spacing (they merge), a table without columns is empty, and
  `table-layout: fixed` applies to every width but auto and
  max-content.
- Overflow: boxes whose overflow is not visible clip their contents and
  (except overflow: clip) are scroll containers; their scrollable
  overflow is computed after layout. The root's overflow, or the body's
  when the root's is visible, is the viewport's
  (`Web.Layout.ViewportOverflow`, CSS Overflow 3.3): that element does
  not clip, and the viewport shows no bar along an axis it makes hidden
  (`body { overflow-y: scroll }` over a page of positioned boxes is a
  scroll bar, not a body 0 px tall clipping everything, as YouTube's
  page was). Nor does the user scroll the viewport along that axis (the
  web view's wheel, keys and ScrollBy, a frame view's ScrollViewportBy):
  a consent dialog that sets the body's overflow to hidden keeps the page
  still; scripts still scroll it.

`Web.Layout.Dump` writes the layout tree as text (box kind, element,
border box in document coordinates, lines and fragments) for the tests.

**Inline SVG** (`Web.Svg.InlineImages`): an outermost `<svg>` is a
replaced box whose image is its subtree drawn by libsvg. The DOM's SVG
elements and text are copied into libsvg's nodes with the styles libweb
computed (page sheets, presentation attributes, inheritance from the
page); libsvg asks back for the styles of content a `<use>`
instantiates (`TDocumentStyler.ResolveStyleUnder`, which also parses
the hints of elements in a hidden sprite sheet), for glyphs (libweb's
font matching) and for elements named by id outside the subtree (a
page's sprite of symbols). The box tree builder keeps one image per
element and makes it again when a signature of the subtree (nodes,
attributes, text, style objects) changes, keeping the replaced one
until the next replacement; images are drawn when painted, at the size
shown. A change inside the subtree after layout (an attribute, a style,
a CSS animation of a descendant) and a paint-only change of the svg
element's own style mark the svg's boxes for building again, which is
what asks for the image again (a replaced box that was only laid out
again kept its old picture: Turnstile's success mark stayed at its
animation's first frame). The svg element's opacity is drawn by its
box, so libsvg leaves the root's opacity out for inline SVG
(`TSvgDocument.HostDrawsRootOpacity`; drawn twice before). Without width and height the box takes the SVG's natural size:
an outer `<svg>` has one only from width and height attributes in
absolute units (their default is 100%), so one with a viewBox alone has
a ratio and no size, fills its containing block's width and takes its
height from the ratio (as Firefox's SVGOuterSVGFrame; Google's apps
button was 150 x 150 instead of 24 x 24), with no size or ratio 300 x 150.

## Painting and hit testing (Web.Paint)

`Web.Paint.Builder` turns the laid out tree into a display list
(`Web.Paint.DisplayList`: small records of one kind each, bounds in
document CSS pixels, color, source box, and an index into side arrays
for radii, border sides, text runs, images, gradients, shadows and
strings) in the painting order of CSS 2.2 Appendix E: each stacking
context paints its background, negative z-index contexts, block
backgrounds in tree order, floats, inline content (inline boxes'
backgrounds and borders on each line, text with decorations and a
text-shadow copy, atomic inlines, replaced content), positioned
descendants with z-index auto/0 in tree order, positive z-index, then
outlines. Floats and atomic inlines paint as if they were stacking
contexts; positioned boxes with z-index auto paint their own content
there, while their positioned descendants are layers of the enclosing
stacking context (a z-index: 100 menu inside position: relative goes
over a later z-index: 1 box). An integer past 32 bits is clamped when
parsed (CSS Values; hCaptcha puts its challenge at z-index:
9999999999999, which was rejected and left at auto), and the stored
value (a Single, which rounds the highest integers up past
High(Integer)) is clamped again when read (`IntegerOfComputed`) rather
than wrapping to the lowest. A transform's translations (translate(),
translateX/Y, translate3d, a matrix that only translates, the translate
property; percentages of the border box) move the box like a relative
offset (`Web.Layout.Transforms`), so it is painted, hit and measured
there; a change of them lays the box out again (scMove). Any other
transform (scale, rotate, skew, matrix, the rotate and scale
properties, 3D functions flattened to the plane by
`Css.TransformMatrices`: matrix3d's 2D part, rotateX/Y as the squash
their projection gives, translateZ and perspective dropped) is one
matrix about transform-origin (of the border box) and the box's
stacking context is a transform group (`diPushTransform`, the matrix in
the list's `Transforms`; its bounds: what the group draws). The raster
draws the group untransformed into a surface covering only what can
show through the clip (the clip mapped back through the matrix, within
the bounds, at most 8192 px a side) and composites it through the
matrix with libdrawing's pattern fill (sampled between pixels unless the
matrix is a whole-pixel translation). Hit testing maps the point
through the inverse (clips outside the group are tested where they
were pushed), and getBoundingClientRect gives the bounds of the box
after its and its ancestors' transforms (`TransformRectangle`). Overflow clips become clip
pairs (rounded with border-radius), scroll containers move their
contents, opacity becomes a group, fixed boxes are marked to ignore the
viewport's scroll. Sticky boxes (`Web.Paint.Sticky`, CSS Positioned
Layout 3.4) keep their insets from the scrollport's edges while their
containing block (its content box less their margins) is in view:
under the viewport the list holds a sticky push/pop with those limits
and insets and painting and hit testing work out the offset for the
scroll offset of the moment; inside an inner scroll container (whose
offset is known when the list is built) the offset is applied then.
A sticky inline box sticks by the rectangle around its fragments, and
an anonymous block around it is not its containing block (its parent
is, as in browsers).
Masks (`mask-image`, `-position`, `-size`, `-repeat`, `-origin`,
`-clip`, `-mode`, the `mask` shorthand and the `-webkit-` names) are a
mask group: its image layers (url() images and gradients, laid out like
background layers) drawn first, then the content, composited through
the layers' alpha; an image not loaded (or not decodable) masks
everything out, as the spec says (Wikipedia's icons are masks of SVG
images over currentColor). Each layer is drawn in its own mask-clip box
(the group's clip is the widest of them) and a layer above the bottom
one combines with those below by `mask-composite` (add, subtract,
intersect, exclude: `diPushMaskLayer`, a group composited into the mask
by alpha): YouTube's buttons draw a rim light as content-box excluded
from border-box. The `filter` property (`Web.Paint.Filters`, Filter
Effects 1) makes a filter group (`diPushFilter`, inside the mask and
opacity groups): blur() (Drawing.Blurring's three box blurs; the group
reaches past the clip as far as the blur does, so what is drawn there
blurs in), brightness(), contrast(), grayscale(), hue-rotate(), invert(),
opacity(), saturate() and sepia() (the spec's matrices and transfer
functions on unpremultiplied sRGB) and drop-shadow() (the group's alpha
in the shadow's colour, currentcolor by default, blurred by half the
radius as standard deviation, moved and drawn under the group; the group
reaches as far as the offset and blur do); url() references are not
drawn. The root's (or body's) background paints the canvas.
Backgrounds have all their layers: color, url() images (sized with
background-size auto/cover/contain/lengths, positioned, repeated) and
gradients (`Web.Paint.Gradients`: linear and radial, repeating,
directions, angles, corners, shapes, sizes, positions, stop fixup,
premultiplied sRGB), clipped by background-clip and origin.

`Web.Paint.Raster` draws a list with libdrawing onto a surface showing
the viewport, for a damaged rectangle only (everything outside it is
skipped), at the device scale and the viewport's scroll offset:
coverage-shaped (anti-aliased) rectangles with elliptical corners (a
libdrawing addition), borders of every style (solid, dashed, dotted,
double, groove, ridge, inset, outset; one ring when rounded), glyphs from
libfont's glyph cache, images scaled and tiled (a scalable image, SVG,
drawn again at the device size of the tile instead, so it stays crisp at
any zoom and pixel ratio), gradients per pixel, box
shadows as a blurred mask (outer and inset) blended in pixel values like
other browsers (`BlendMaskSpan`: libdrawing's gamma-correct coverage
blending is for anti-aliasing only; a translucent colour is put over
the pixel the usual way and only that is mixed by coverage, so a 0.2
black shadow and 54% placeholder text come out as dark as in Firefox,
not half as dark), the controls
(check boxes, radio buttons, meters, text field values), clip regions,
opacity groups and masks on transparent surfaces and rounded clips
composited through their coverage.

What would be done again on every paint is not. A group's surface is
only as big as what it draws within its clip (`Web.Paint.GroupExtents`
works out, once per list revision, every push item's ink bounds: items
widened by their shadow blur or font size, nested clips, transforms and
filter blurs; fixed and sticky subtrees fall back to the clip), and
group surfaces come from a small pool (`Web.Paint.SurfacePool`). An
opacity group of one rectangle, gradient, shadow or image is drawn
without a group, the item at the group's opacity (Gecko's
ApplyOpacityToChildren); a fully transparent one is skipped. Gradients
are drawn from a ramp of colours between each pair of stops (the stops
still decide the pair, so hard stops stay sharp) with the position
split into a column and a row part, one colour per row when the
gradient only runs down. Box shadow masks (`Web.Paint.ShadowCache`, by
their geometry relative to the mask, 32 MB) and smoothly scaled images
(`Web.Paint.ImageCache`, by image, pixels, part and size, 64 MB; checked
against a checksum of the source when the list was rebuilt, since only a
rebuild can follow changed pixels) are kept in least recently used
caches (`Web.Paint.PaintCaches`).

**Paint damage** (`Web.Layout.Damage`, `TDocumentLayout.PaintDamage`).
The layout tells its owner what may look different since the owner last
painted (`AcknowledgePaint`): everything, or a few rectangles in
document pixels. A paint-only style change on a box adds the ink bounds
of the box and its descendants before and after the change
(`BoxInkBounds`: border boxes, the extents of overflowing content, box
and text shadows, outlines, glyph overhang, through the box's transform;
up to a clipping box; not known under a fixed or sticky ancestor, a
filter or a transform below, or past 2000 boxes, which damages
everything); a frame whose document changed adds its box; an image that arrived
for an `<img>` adds where its box drew (and lays out again only when
its natural size changed). Boxes built again and layouts damage
nothing themselves (`DamageLayout`): the owner finds what they changed
by comparing display lists (below); inside inline SVG, which draws its
subtree into an image the list cannot see, they damage everything, as
do new font faces and new pixels in an image the list draws (a canvas,
a video). A viewport scroll is told apart (`PaintDamage(Rectangles,
ListChanged)` leaves it to the owner, which moves its pixels). Changes
that draw nothing damage nothing and leave the paint
version alone: text, children, attributes and style changes inside a
subtree that is not displayed, an attribute of an HTML element that
painting does not read (`AttributesDrawn`: text areas, buttons, meters,
progress bars, media, canvases, options; inline SVG draws its
attributes). An online shop's product page with loading spinners and
shimmering placeholders repainted the whole viewport 25 times a second
(14 s of 60 in painting), now only when something in view changes (1.4
s).

**Display list comparison** (`Web.Paint.ListSignatures`). What a layout
changed is found as Gecko's display-list-based invalidation finds it:
the painter signs each list as it builds it (one unit per item, a hash
of everything drawing reads from it, a key of what it draws without
where and the DOM node it is for, and its ink rectangle; a fixed,
sticky, transformed, filtered or masked group is one unit, anchored to
the viewport or its sticky offset), and the owner compares the
signature its pixels show with the new one: units pair in order by key
(near the last pair, or confirmed by the next three); a pair that
draws the same is left alone, one that changed damages where it was
and where it is (a plain rectangle of one colour or a clip without
corners only the strips between the two, a border only along its
edges, a clip only over what it holds), units without a pair damage
where they draw, all culled to the viewport (more than 64 rectangles
are joined; a moved group nested in another fixed or sticky one makes
the answer unknown: everything). Controls never compare equal (their
look is read at painting). Content appended below the fold paints
nothing; on Amazon's product page the paints before the load event
went from 113 whole viewports to 32 viewports of pixels (25 whole).
A list is painted only at the box tree generation it was built at
(`TreeGeneration`: an update that built or laid out boxes moves it,
since the list reads the boxes); otherwise it is built again first.

**Viewport backing** (`WebView.ViewportBacking`). The engine view's
pixels and what is wrong with them, shared by the web view and
webbrowse: `Sync` takes the layout's damage at the offset the pixels
show, compares the painter's list with the one they show, then follows
the viewport's scrolling (moves the pixels and dirty areas, adds the
strip scrolled in and the fixed and sticky boxes; a fractional,
sideways or longer step paints everything); `PaintDirty` paints from
the list as built (`PaintAsBuilt`), so a paint between layouts (a wheel
step while a layout waits for the next frame) never lays out: layout
happens only at the frame tick (`RenderFrameSteps`), once per frame, as
at Firefox's refresh driver. Scrolling only sets the offset; the
backing catches up at the next paint, however many steps came between.
`tools/WebLayoutTest` (`WebLayoutTest.BackingScroll`) scrolls fast
among appended, inserted, removed and restyled boxes, deferred layouts,
lists built by hit tests, an inner scroller, fixed and sticky boxes,
borders and clips resized, and checks every paint against the page
painted whole, and every list built from the last one against a list
built anew.

**Display port.** With a margin (`EnsureSize`'s third argument; the
content process asks for half the view's height, at most 1024 rows) the
backing reaches that many rows above and below the viewport and paints
them like the viewport, as Gecko paints a display port for APZ: scrolled
into, they are already there, and a browser moving the picture while
the renderer is busy has the page to show. The port holds only what
scrolls (`TRasterLayers`: the raster leaves the fixed groups out, or
draws only them over transparent pixels keeping the clips and groups
around them); the fixed boxes go to a layer of the viewport's size,
painted whole whenever the list or the layout's paint damage changed,
which the view draws over the port's viewport rows and which stays put
while the browser moves the port. Sticky boxes stay in the port and
move with it until the renderer catches up (Firefox moves them on the
compositor). `WebLayoutTest.BackingScroll` runs its fast scrolling with
a port too, checking the port against what scrolls painted whole and
the fixed layer against the fixed boxes painted whole.

**Dirty areas** (`WebView.DirtyAreas`). Up to 24 rectangles, which may
overlap; a new one joins another only when their bounding box is at
most 1.25 times their two areas or wastes at most 64x64 pixels, so a
resized border keeps its edge strips apart instead of repainting all it
encloses (on overflow the pair wasting least joins). The painter paints
them all in one pass over the list (`PaintAreasAsBuilt`, the raster's
clip a region of the rectangles); painting twice is harmless since
every area is filled with the canvas colour first.

**Incremental display lists** (`Web.Paint.Builder`). A build copies
what did not change from the list before (the painter keeps two lists
and swaps them), as Gecko's retained display lists keep the items of
frames not marked modified. Each box remembers where its items went in
the last build for each flow phase and as a layer (`PaintRanges`:
first item, count, its place and size). The layout stamps boxes with
the global `PaintEpoch` when anything about them changes (`PaintStamp`,
carried up to the root; `MarkPaintChanged` from DOM and style changes,
layouts that ran, scrolling of their scroller, images taken), and a box
whose text decoration changed stamps its subtree (`SubtreePaintStamp`,
since decorations reach descendants' text without being inherited). A
box's items are copied (with their radii, borders, texts, images...
added to the new list) when its range is from the last build, at the
same place and size, and neither it nor anything below or a decorating
box above was stamped since; the ranges of the boxes inside it are
moved along through a log of ranges ordered by when they ended. A new
tree, a changed viewport, fonts, url() images, frames and `DamageAll`
start again (`PaintReuseGeneration`). On Amazon's product page 77% of
the items of a build are copied, and the paint time per frame painted
went from 5.9 to 4.6 ms. The signature is still made over the whole
list.

**First paint and parser batches** (`Web.Layout.FrameSchedule`). A
frame lays out and paints unless the document is render-blocked (as
HTML's "render-blocked" and Firefox's first-paint suppression): while
an HTML document is loading without a body, or style sheets requested
by the parser before the body (or with `blocking=render`) and matching
their media are pending (`TDocument.RenderBlockingCount`), at most 3
s from the document's adoption; the engine keeps the old page's pixels
meanwhile. Afterwards, a layout that only parser insertions made due
(`TDocument.ParserMutating` around parser calls; `DueOnlyToParser`)
waits until 120 ms passed since the last layout while the document is
loading, as Firefox's content sink notifies layout every
`content.notify.interval`; scripts see the DOM at once, and anything
else (a script, a resize, an image) lays out at the next frame. Amazon
first paints at about 2.1 s, after its head sheets (0.4 s before, from
a page without styles); `webbrowse -p` counts the frames held, and
`--every-frame` turns the schedule off.

**Image identity** (`Image.Model`). Every image has a serial and a
pixel generation, which a canvas or video frame bumps when it writes
pixels in place (`PixelsChanged`); the scaled image cache and the list
signature key on them instead of checksumming every source image on
every build.

**Scroll damage** (`Web.Paint.ScrollDamage`). When the viewport scrolls
and its painted pixels are moved along, what is wrong afterwards are
the boxes that do not move with the page: a fixed box (where its pixels
went and where it stays) and a sticky box under the viewport whose
offset changed (where it was and where it goes), found from the extents
of the display list's fixed and sticky groups (`Web.Paint.GroupExtents`).
One nested in another or inside a transform, filter or mask makes the
answer unknown and the owner paints everything.

`TDocumentPainter` (`Web.Paint.Painter`) keeps a layout's display list,
rebuilt when the layout's `DisplayListVersion` moved, with its signature, and hit tests on the
same list (every box adds a hit area; clips, fixed and sticky boxes respected):
the topmost node at a viewport point, its element and box.

## Resources: what the loader supplies

`TDocumentResources` (`Web.Layout.Resources`, found or made with
`DocumentResourcesOf(Document)`) is how the loader (Web.Loading) hands
results to styling and layout without either knowing the other:

- `SetElementStyleSheet(LinkElement, Sheet)`: the sheet of a
  `<link rel=stylesheet>` (parsed with libcss's `ParseStyleSheet(Text,
  coAuthor, Url)`), taken over; nil removes it. `AddUserStyleSheet`.
  Imported sheets are hung on their `TCssImportRule.StyleSheet`, then
  `StyleSheetsChanged`. `OnImportsNeeded(Sheet, StyleElement)` asks for
  the imports of sheets made from `<style>` elements.
- `SetElementImage(Element, Image)`: an `<img>`'s (`<input type=image>`,
  `<object>`, `<video poster>`) decoded `TImage`, taken over.
- `SetUrlImage(Url, Image)` for url() in style (backgrounds, ...): the
  layout asks through `OnImageNeeded(Url, BaseUrl)` once per URL text (as
  written; BaseUrl is what it is relative to), the loader answers with
  SetUrlImage under the same URL text and base, now or later. A url() in
  an external or imported sheet is relative to that sheet (libcss keeps
  the sheet's URL on the value, `TCssValue.BaseUrl`), one in a `<style>`
  element or a style attribute to the document (base ''): images under a
  site's CSS folder were fetched from the page's folder and 404'd
  (weather.gov, lazarus-ide.org).
- `SetElementImage(Element, Image, NaturalWidth, NaturalHeight)`: with
  the natural size the loader computed (a downscaled image, a srcset
  density), which replaced boxes take as their intrinsic size.
- `FontsChanged` / `NotifyFontsChanged`: the process's font library
  gained web fonts; every layout lays out again (`rcFonts`).
- `SetElementImageProvider(Element, Provider)`: an element that draws
  its own image (a canvas, `Web.Canvas.Elements`). The layout asks
  `ImageProvidersPending` in `NeedsUpdate` and calls
  `TakeProvidedImages` at the start of `Update`: a provider whose pixels
  changed copies them into the element's image when the size is the same
  (`rcImagePixels`: only the paint version moves, nothing is laid out)
  or gives a new image (laid out again as any image). A canvas drawn a
  thousand times between two frames is copied once.
  `ForgetElementImageProvider` when the provider goes.
- @font-face rules of `<style>` sheets load as linked sheets' do: a
  sheet parsed with @import or @font-face rules anywhere in it goes to
  `LoadImportsOf` (`OnImportsNeeded`), which hands it to `SheetReady`
  once its imports are in (at once without any). When the sheet or a
  rule leaves (a new text, CSSOM deleteRule, the element removed),
  `OnSheetObjectRetiring` tells the loader before it is freed: its
  import loads stop and its faces are forgotten.
- `FreeDocumentResources(Document)` when the document goes.

The sink that fills them is `TLayoutResourceSink`
(`Web.Loading.LayoutSink`): the loader's deliveries go to the active
document's resources (others are dropped): link sheets, the imports of
`<style>` sheets (asked of the loader with `LoadImportsOf`, then
`StyleSheetsChanged`; the styler indexes its sheets again when told,
since an import hangs on a sheet already in use), images with their
natural size, url() images fetched when the layout first asks (no-cors,
sniffed, decoded on the page thread, given under the URL text as
written), and @font-face sources: TrueType, OpenType (TrueType or CFF
outlines), collections, WOFF 1 (`Web.Text.Woff` unwraps it with
libcompression's zlib) and WOFF2 (`Web.Text.Woff2`: libcompression's
Brotli, then the glyf and loca tables rebuilt from the transformed
glyf's streams of contour and point counts, flags, coordinate
triplets, composite data, boxes and instructions, the loca format
written into head, and hmtx's left side bearings from the glyphs'
xMin when the transform left them out) join the font library under the
rule's family, weight and style; the fonts made from styles then pick
their faces again in place (`RefreshTextFonts`: no font object goes,
so display lists keep valid pointers) and every layout measures again.
Web fonts are process-wide rather than per document. `SetViewport`
gives the loader's media environment (link media, srcset, sizes).

Changes notify the layout (styles become dirty, replaced boxes take
their images and are laid out again, the display list is rebuilt).

## Canvas (Web.Canvas)

The canvas element's scripting (HTML Standard 4.12.5) is drawn by
`Web.Canvas.*` over libdrawing, libfont and libimage, with the bindings
in `bindings/Canvas.webidl` (`Web.Bindings.Canvas`) and the operations
that settle later in `platform/76-canvas.js`:

- **Surfaces and contexts** (`Web.Canvas.Surfaces`, `Web.Canvas.Elements`).
  A canvas element gets its surface (owned by the element:
  `TNode.CanvasStateObject`) with its first context or when its bitmap
  is read: a libimage `TImage` (ARGB, not premultiplied) sized by the
  width and height attributes (non-negative integers, 300 by 150);
  setting either (the script context's document observer sees every
  attribute change) resets the bitmap and the context. The surface has
  at most one context (2d or bitmaprenderer; getContext for another kind
  is null; webgl, webgl2 and webgpu are null, as there is no 3D yet).
  Contexts, gradients, patterns, offscreen canvases and image bitmaps
  are reference counted (`Web.Canvas.Shared`); a script wrapper holds
  its reference through a handle and the object remembers its wrapper
  while it lives, so script sees one wrapper per object, and a context's
  wrapper keeps its canvas's alive (ctx.canvas).
- **The drawing state** (`Web.Canvas.State`): transform, fill and stroke
  styles, globalAlpha, the operator, line width, caps, joins, miter
  limit, dashes, shadow, text styles, image smoothing, filter and the
  clipping region (a coverage byte per bitmap pixel, never changed in
  place, so saved states share it). save() copies, restore() pops,
  reset() and a resize go back to the defaults.
- **Paths** (`Web.Canvas.Paths`): the CanvasPath methods on libdrawing's
  `TPath`, for the context's current default path (points transformed
  as they are added) and Path2D (kept as given; `new Path2D(text)`
  parses SVG path data with libsvg's parser; addPath with a
  DOMMatrix2DInit). arc and ellipse follow the standard's sweep rules
  (a whole turn at most, the direction asked) as cubic Beziers of at
  most a quarter turn, arcTo the tangent construction in the space of
  the call, roundRect its radii rules (one to four, DOMPointInit or
  numbers, scaled down when they do not fit, negative widths and
  heights flipping the corners).
- **The drawing model** (`Web.Canvas.Rendering`): every fill, stroke,
  text and image makes a layer (the shape's coverage times its paint
  over the area that matters: the bitmap plus what a shadow or filter
  can bring in), then the filter, the shadow (its alpha offset and
  blurred by shadowBlur / 2), globalAlpha, and both composited by the
  operator within the clip; operators that change the destination where
  the source is transparent (copy, source-in, source-out,
  destination-in, destination-atop) composite over the whole bitmap.
  Strokes are made in the user space of the current transform (the path
  through its inverse, dashed and stroked, then transformed back), so
  non-uniform scales and skews give the right outlines.
- **Styles** (`Web.Canvas.Styles`): CSS colours with libcss (serialized
  as #rrggbb, or rgba() with the shortest alpha that gives back the
  same byte), live CanvasGradients (linear, two-circle radial, conic;
  stops in offset order, then the order added; colours mixed without
  premultiplying), CanvasPatterns (a copy of the image, the repetition,
  setTransform; one made from a cross-origin image taints the canvas it
  is used on).
- **Text** (`Web.Canvas.Fonts`, `Web.Canvas.Text`): the font attribute
  is CSS's font shorthand through libcss (CSS-wide keywords and var()
  refused; relative sizes against 10px), the face chosen by libweb's
  text fonts and cached; fillText and strokeText place the glyphs
  (fallback faces, kerning, letterSpacing and wordSpacing), anchor them
  by textAlign and textBaseline, squeeze to maxWidth and turn the
  TrueType or CFF outlines into a path, so text takes every transform,
  style, shadow and operator. measureText gives the advance, the ink's
  box from the outlines, and the font's and em square's extents
  relative to the baseline.
- **Images**: drawImage takes an img (its decoded image at its natural
  size; one not loaded draws nothing, a broken one is an
  InvalidStateError), a canvas, an OffscreenCanvas or an ImageBitmap (a
  video draws nothing until media play), clips the source rectangle to
  the source with the destination, and samples it as a pattern through
  the inverse transform (bilinear unless imageSmoothingEnabled is
  false). An image that is not same origin, data:, blob: or fetched with
  CORS (crossorigin) clears the canvas's origin-clean flag;
  getImageData, toDataURL, toBlob and convertToBlob then throw a
  SecurityError.
- **Pixels**: getImageData (outside the bitmap is transparent black),
  putImageData with a dirty rectangle (no transform, clip, alpha or
  operator), createImageData and the ImageData constructor (WebIDL's
  overloads resolved by hand; the Uint8ClampedArray is kept alive
  through the wrapper, `TBindingTracedObject`). alpha: false keeps every
  pixel opaque.
- **Filters** (`Web.Canvas.Filters`): "none" or blur, brightness,
  contrast, drop-shadow, grayscale, hue-rotate, invert, opacity,
  saturate and sepia, on sRGB values; url() is not accepted (the
  attribute keeps its value), as there is no SVG filter engine.
- **Encoding** (`Web.Canvas.Encoding`): PNG, image/jpeg (quality 0 to 1,
  0.92 otherwise; composited onto black first) and image/webp (lossless)
  with libimage's encoders; other types give PNG, no pixels "data:,".
  toBlob calls back in a task, convertToBlob settles a promise.
- **OffscreenCanvas, ImageBitmap**: OffscreenCanvas (an EventTarget) has
  the same contexts on its own surface (OffscreenCanvasRenderingContext2D
  is the same drawing code), width and height that reset it,
  transferToImageBitmap and convertToBlob; transferControlToOffscreen
  makes the element a placeholder whose layout image comes from the
  offscreen canvas. createImageBitmap takes every image source, ImageData
  and Blobs (decoded with libimage, EXIF orientation applied), with a
  crop rectangle (outside is transparent), resizeWidth/resizeHeight
  (pixelated: nearest) and imageOrientation flipY; it rejects as the
  standard says (RangeError for an empty crop, InvalidStateError for an
  undecodable Blob). ImageData and ImageBitmap are serializable and
  ImageBitmap and OffscreenCanvas transferable: the structured clone
  asks the platform's clone hooks (`platform/54-structured-clone.js`), and the
  workers' postMessage moves the canvas objects of its transfer list
  (`internal.cloneWithTransfer`). Workers get every canvas interface and
  createImageBitmap (they are realms on the window's thread, so an
  offscreen canvas drawn on in a worker is read directly).
- **On the page**: the canvas element's surface is its image provider
  (see Resources below): drawing marks it, and at the next layout the
  pixels are copied into the element's layout image, drawn like any
  replaced element's image (scaled to the box with the device scale;
  the bitmap is in CSS pixels as the standard has it, pages that want
  device pixels size it by devicePixelRatio).
- DOMMatrixReadOnly and DOMMatrix (`platform/70-matrix.js`, Geometry
  Interfaces Level 1, with WebKitCSSMatrix and SVGMatrix as aliases)
  came with getTransform: sequences of 6 or 16, CSS transform lists,
  fromMatrix and the typed arrays, every operation and its Self form,
  inverse, transformPoint, toString and toJSON.
- WebIDL attributes of an enumeration type now ignore a string that is
  not one of its values (WebIDL 3.7.6) instead of throwing
  (`Web.Bindings.Dispatch`), as ctx.lineCap = "bogus" must.

Tests: `tools/WebScriptTest/scripts/canvas.js` (about a hundred
checks: state and attributes, every operator, paths, strokes, dashes,
transforms, clips, gradients, patterns, shadows, filters, drawImage,
ImageData, Path2D, encoding, OffscreenCanvas, ImageBitmap, clones,
toBlob and createImageBitmap), `WebLoadTest.Canvas` (a fetched page:
images drawn, cross-origin tainting, text with the system fonts, the
layout taking the pixels and painting them), `DrawingTest.Compositing`
(operators and blend modes by hand, blurs, conic gradients, one-axis
patterns). Measured against Firefox on a test drawing of every feature
(800 x 600: paths, joins, arcs, gradients of the three kinds, dashes,
shadows, text, transforms, operators, clips, patterns, round
rectangles, curves, drawImage smoothed and not, a blur filter),
`compare-sites.py` scores 0.2 (0 alike, 100 nothing alike); the text
differs by its fonts.

## The web view's API

    Layout := TDocumentLayout.Create(Document);   { resources found by document }
    Layout.SetViewport(WidthCss, HeightCss, Scale);
    Layout.Update;                                 { after any change; NeedsUpdate says if one is due }
    Painter := TDocumentPainter.Create(Layout);
    Painter.Paint(Surface, DamagedDeviceRect);     { the surface shows the viewport }
    Hit := Painter.HitTest(XCss, YCss);            { Hit.Node, Hit.Element, Hit.Box }
    Layout.ScrollContainers                        { viewport first: rects, scroll sizes, offsets }
    Layout.SetScrollOffset(NodeOrNil, X, Y); Layout.GetScrollOffset(...)
    Layout.SetElementStates(Element, [esHover, esFocus ...])
    Layout.DocumentWidth / DocumentHeight / NodeBounds(Node, ...) / PaintVersion
    Layout.DisplayListVersion                      { PaintVersion less the viewport's scrolls }

DOM changes reach the layout through the document observer, so a web
view only calls Update (and repaints when PaintVersion moved).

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
      [--do STEP]... [--hover N] [--profile] [--heap-profile] [-f FONTDIR] [-v] URL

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

## Printing (WebView.PrintJob)

A document prints with its own layout: `TDocumentLayout.SetPrintMedia`
styles it for print media (`@media print` applies, screen-only rules do
not, hover and pointer are none) and the viewport becomes the page box:
the paper less its margins, in CSS pixels at the settings' scale (0.75
points a CSS pixel at 100 %). With `UsePageRules` the page's `@page`
rules (no selector, at the top level or in a matching `@media`) give
the size (lengths, a5, a4, a3, b4, b5, letter, legal, ledger, portrait,
landscape) and the margins (`WebView.PageRules`). Margins leave at least
an inch of page. The display list is built anew into a list of its own
(without backgrounds unless they are printed: `BuildDisplayList`'s
`Backgrounds` leaves out background colours, images and box shadows),
then the layout goes back to the screen.

Pagination (`WebView.PrintPagination`) cuts the long layout into
slices a page high: at the first forced break on the page (break-before
or break-after page, always, left, right, recto, verso, and the legacy
page-break-* that libcss maps to them, on in-flow block boxes), else as
low as it can without cutting a line box, a replaced element or a box
with break-inside: avoid that fits on a page, else at the page's
height. A slice under a fifth of a page is not made. Fixed boxes are on
every page.

`WebView.PrintPdf` draws each slice into a libpdf `TPdfCanvas`:
rectangles and rounded rectangles, borders (solid, double, dashed,
dotted; rounded uniform ones as rings), clips (rounded as paths),
transforms, opacity (multiplied into colours), text as the glyphs
layout placed (system faces embedded from their files and subset, web
fonts from their outlines; selectable and searchable), images (vector
ones rendered at twice their size; tiled backgrounds as tiles), and
links as link annotations. Gradients, shadows, form controls, frames,
masks and filters are drawn by the page's raster at 2 device pixels per
CSS pixel and put in as images. `WebView.PrintJob` adds the headers and
footers in a sans-serif face. web-layout-test's Printing checks prints
a page with print and screen rules, forced breaks and 60 lines, and
reads the PDF back with libpdf (page count, size, text per page, every
line whole on one page, headers and footers, a page range); it leaves
build/tools/web-print-test.pdf and web-print-backgrounds.pdf to look
at.

Not done: break-before/after: avoid, orphans and widows, named pages
and `@page :first`/margin boxes, fragmenting borders and backgrounds
across pages (a box cut by a break is drawn cut), repeating table
headers, `print-color-adjust`, shrink-to-fit.

## Not done yet (layout and painting)

A legend in a fieldset that is a flex or grid container, fit-content() and the content keywords for min-width, max-width and
heights, Grid's subgrid, dense packing, baseline alignment, named lines and the
full intrinsic track sizing algorithm, collapsed borders in styles
other than solid and double (drawn solid), multi-column layout, writing modes and bidirectional text
(rtl only flips text-align), shaping beyond kerning (ligatures, complex
scripts: Arabic draws unjoined), emoji ZWJ sequences and flags (their
parts draw one by one), a collection's face chosen by language (its
first is used), ::first-line and ::first-letter, inline boxes
split around blocks (blocks inside inline boxes take lines of their own
instead),
perspective and preserve-3d, filters, blend modes, clip-path, border-image, conic
gradients, text-shadow blur, outlines following border radii, the
`visibility: collapse` of table parts.

`make web-load-test` (in `make test`) builds `tools/WebLoadTest` with
libhttp, libcss, libimage and what they need, with range checks. It
checks the event loop with a hand-driven clock (tasks against
microtasks, sources, timer order, clearing, nesting clamps for
timeouts and intervals, frame callbacks, 200 tasks posted from another
thread, dropping a group, the id map), the fetch layer's rules (MIME
types, data: URLs and base64, sniffing, every referrer policy, HSTS,
CSP, mixed content, CORS and preflights), the fetcher against an
in-process site (a libhttp connector of in-memory pipes to HTTP/1.1
server threads whose routes can send bodies in pieces behind a gate:
the fields sent, redirects and their limits, CORS with a cached
preflight, mixed content blocked before any request, HSTS, schemes,
sniffing, nosniff, file: in pieces, cancelling), and documents through
a navigable with a recording sink, observer and script executor: the
first piece parsed before the rest arrives, readyState and events in
order, style sheets with imports, media, alternate and disabled holding
the load event, fonts, srcset at a pixel ratio of 2, downscaling, the
favicon, a late meta charset restarting the parse, text and error
documents, downloads, scripts in order with the preload scanner
fetching ahead, unload events, and history (fragments, back, forward,
reload). Then a page rendered end to end: a navigable with the layout's
sink loads a page with a linked sheet, a `<style>` with an @import, an
image, a url() background and web fonts (TrueType and WOFF made from
DejaVu Sans Mono) from the in-process site; the layout dump has the
sizes those give, the background and the image are painted, and the
web fonts measure. And a scripted page through `TPageScriptExecutor`:
inline, external and deferred scripts in order, document.write,
DOMContentLoaded and load at the page's listeners and handlers,
setTimeout, document.cookie without the HttpOnly cookie, readyState and
location, an onclick attribute, alert and pushState.

Then a fuzz test of editing (`WebLoadTest.Editing`): a hostile page
(`tools/WebLoadTest/editing-fuzz.html`) whose listeners replace,
remove, move, hide, retype and disable the fields being typed into,
rebuild forms, clone its body and move the focus during keydown,
keypress, keyup, input, focus and change events (and in microtasks,
timers and frames after them) is given 2500 seeded random key presses,
edits and clicks the way the web view gives them (webbrowse's
`TPageInput`: keydown, keypress, `WebView.FieldEditing`, keyup;
mousedown, focus, mouseup, click; change when the focus leaves a
changed field), with layout, painting, hit testing, the caret's reads
and both collectors between steps. It passes when it survives with
every field's selection within its value, the document whole, the page
not navigated (every submission cancelled or of a detached form) and no
uncaught script errors. `WebLoadTest editing` runs it alone,
`WEB_EDITING_VERBOSE=1` prints a line a step, `JS_GC_STRESS=1` makes
the engines collect every 16 KiB. It found the script clones that ran
again, a detached form submitting, and empty root arrays failing range
checks in the collector.

And a fuzz test of the pointer (`WebLoadTest.Pointer`): a long generated
page (`tools/WebLoadTest/pointer-fuzz.html`: a sticky header and
section titles, a fixed footer, floats, transformed, animated and
absolutely placed paragraphs, an inner scroll container, a frame) whose
listeners on every mouse event, selectionchange, timer and animation
frame read sizes (laying the page out inside the event), remove,
replace, split, merge, move and hide the text under the pointer and in
the selection, set the selection (also into a detached tree), delete it
from the document and scroll, is given 3000 seeded random moves,
presses, drags (past the viewport's edges, the wheel turned in the
middle), releases, double and triple clicks, wheel steps, resizes,
copies and select-alls through `TPagePointer` (`WebBrowse.Pointer`: the
web view's pointer steps over its `TPageSelection`), with the layout
brought up to date or left behind (as the web view puts a slow layout
off), painting, hit testing, the selection's rectangles and both
collectors between steps; then 600 more with the engines collecting
every 16 KiB; then a wheel storm of 2000 steps, most of them bursts of
10 to 60 wheel steps both ways with the pointer moving over the page,
the layout left behind, and tasks, rendering steps, animations, hit
tests and resizes in between. It passes when the document's selection stays in the
document, the view's selection in its current index, its text and
rectangles readable, and no script error is uncaught. `WebLoadTest
pointer` runs it alone, `WEB_POINTER_VERBOSE=1` prints a line a step.
It found a removed frame's freed document painted from a stale box and
a steep edge rounded to cell -1 in libdrawing's rasterizer.
webbrowse's `--do` drives the same pointer on real sites: `scroll:DY`,
`hover:X,Y`, `press:X,Y`, `move:X,Y`, `release:X,Y`,
`drag:X1,Y1,X2,Y2`, `dblclick:X,Y`, `tripleclick:X,Y`, `selectall` and
`copy` (prints the selected text). The pointer is hit tested through
src frames as the web view does (`HitTestThroughFrames`): mouse events
go to the frame's element with client coordinates in the frame's
viewport (the hover's :hover states and the text selection stay the
top-level document's).

`make web-script-test` (in `make test`) builds `tools/WebScriptTest`
with libjavascript, libcss and libhttp's URL units. Each
`scripts/*.js` runs in a fresh window over its `scripts/*.html` page (or
an empty one) with a test environment (timers fired as tasks, external
scripts served from a table, navigations recorded) and makes its checks
with `check()`: tree changes and serialization, events (order, once,
stopping, canceling, handlers, the window in the path, exceptions in
listeners), wrapper identity and prototype chains, selectors,
reflection and form controls, parsing with scripts and document.write,
MutationObserver records and their microtask, ranges (live adjustment,
the content operations) and the selection, the CSSOM, MessagePorts
between realms and frames by name, TextEncoder/TextDecoder,
atob/btoa, structuredClone, URL and URLSearchParams, the window and the
timers. The Pascal side checks that unreachable wrappers are collected
and their nodes freed, that expandos and listeners live while their node
is in the document, that detached cycles go in one collection, events
made by native code, events the engine fired kept by a listener past
their dispatch and a collection (the DuckDuckGo crash) and an event
keeping a target that is not a node, fetched scripts in parser order, a
document outliving its context, and prints the bytes per wrapper. Freed
memory is overwritten first (`WebScriptTest.Poison`), so a read of a
freed object fails instead of finding stale contents.
`JS_GC_STRESS=1` makes the engines collect every 16 KiB.
