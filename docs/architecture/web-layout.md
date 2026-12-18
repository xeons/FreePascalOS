# Web engine: style, layout and painting

<!-- summary: Web.Style, Web.Text, layout, the web view's API -->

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
when the attribute changes), and allocates nothing per element. Only a
styler makes node data (and frees it): for detached elements and those
of documents nobody styles (DOMParser's, XHR's, the content filter's)
the adapter reads the id and the element's own cached class atoms
(`TElement.ClassAtomList`) each time, so querySelector there neither
leaks data nor matches attributes as they were before a change; script
animations likewise mark only elements that have data. The states
of the dynamic pseudo-classes come from the node's data (set by the web
view: hover, focus, active ...) plus those the document gives (links,
disabled/enabled/checked controls, required, read-only, placeholder
shown, open details).

Each styled node has a small record in its `LayoutData` slot
(`Web.Style.NodeData`): its computed style and those of its ::before,
::after and ::marker, its parsed style attribute and presentational
hints, its id and class atoms, its states, dirty bits and its first box. The record
is freed when the node leaves the document.

Styling goes down the tree recursively, and so do building boxes,
layout and painting; script can nest elements far deeper than the HTML
parser does (`MaximumTreeDepth`, 512). `StyleChildren` stops at
`MaximumStyledDepth` (the same 512, like Gecko's frame depth limit):
elements below are not styled, so they get no boxes and are not shown,
and a 50000-deep tree built by script renders within a 1 MiB stack.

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
browsers (below). A block inside an inline box splits it (CSS 2.2
9.2.1.1): the block takes lines of its own and the inline's fragments
before and after it carry its start and end edges. `Web.Layout.Counters` applies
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
  without offsets and moved when painted (below). A positioned inline
  box is the containing block of the absolute boxes inside it
  (`Web.Layout.InlinePositioned`, CSS 2.2 10.1): the rectangle from the
  padding edges of its first and last fragments, or the parts beside
  the blocks it holds; such a block and its children move with the
  inline's relative offset, and getClientRects gives them as the
  inline's parts (empty parts left out of the bounds).
  The placement itself is `Web.Layout.PositionedPlacement`: with both
  insets set and no auto margins, justify-self and align-self place the
  box inside the inset-modified containing block (an overflowing box is
  kept inside it, as CSS Box Alignment's safe default does).
- Anchor positioning (CSS Anchor Positioning 1):
  - anchor() and anchor-size() are calc nodes (`Css.Calc`), allowed
    only in the insets (both) and in sizes and margins (anchor-size).
    Layout resolves them through a resolver callback; an anchor that is
    missing or not acceptable makes the fallback apply, or the property
    its initial value.
  - `Web.Layout.Anchors` finds the anchor: the last box with the
    anchor-name in tree order that is inside the containing block, not
    the positioned box or inside it, and laid out before it (its outermost
    absolute ancestor comes earlier). Rectangles are relative to the
    containing block, with relative offsets and scrolling applied.
  - `Web.Layout.AnchorStyles` derives a used style from the element's
    (`TCssComputedStyle.Derive`): anchor functions become lengths, a
    position-area turns auto insets into 0 and aligns towards the anchor,
    try tactics flip the insets, margins, sizes, alignment and anchor
    sides. The element's own style is put back before each layout.
  - `Web.Layout.AnchoredBoxes` lays out the options: the base style, then
    each position-try-fallbacks entry (a position-area, or an
    @position-try block re-cascaded onto the element as the last author
    declarations, plus tactics). The first that fits in the containing
    block is used (with position-try-order, the fitting one with the most
    room); none fitting keeps the base. position-visibility hides the box
    (`bfAnchorHidden`) when it overflows (no-overflow) or its anchor is
    clipped out (anchors-visible).
  - Not done: scroll-following of anchors in scrollers, implicit anchors
    (popovers, pseudo-elements), anchor-scope, vertical writing modes
    for position-area and the logical sides, and the CSSOM
    CSSPositionTryRule.
- Ruby (`Web.Layout.Ruby`, CSS Ruby 1): a ruby container is an atomic
  inline (`bfRuby`) whose children the tree builder makes blocks: its
  rb and rt (rtc) children, and each run of other content in an
  anonymous base (white space between them goes; an annotation outside
  a ruby gets an anonymous one; an empty ruby stays an empty inline).
  Bases pair with annotations by segment and make columns as wide as
  the wider, both centred. A base or annotation of one line is trimmed
  to its content area, as the ruby container itself is: the annotation's
  line box sits on the bases' em box (over, or under by the container's
  ruby-position), and what reaches beyond the bases' half-leading is
  added to the container as margins, so the line grows only by that
  (Firefox's line heights). Transforms do not apply to ruby parts. Not
  done: ruby-align (always centred), line breaks inside a ruby, spans
  of one annotation over several bases, inlinizing blocks in ruby.
- Emphasis marks (`Web.Text.Emphasis`, CSS Text Decoration 3): the
  mark of text-emphasis-style (shapes filled or open, or a string's
  first character) in half the font size, its em box on the text's em
  box, over or under (auto is under for Chinese); none on spaces,
  controls, unassigned code points and punctuation. An inline box with
  marks gets the leading they need on their side (`AddEmphasisLeading`
  in `Web.Layout.Inline`); `Web.Paint.Builder` draws them centred over
  each character. Vertical writing modes are not done.
- Replaced elements (`Web.Layout.Replaced`): intrinsic sizes from the
  image (or 300x150, or the controls' font-based sizes), the ratio kept
  when one side or a min/max applies; object-fit and object-position
  when painting. Only images have a ratio: a form control's width and
  height are independent (a text field 100% wide keeps one line's
  height; it was scaled to 61 px in YouTube's search box), and a text
  field's line is its line-height when one is given. A drop-down
  select (`Web.Layout.FormControls`) is as wide as its widest option
  or label plus Firefox's 18 px arrow (none with appearance: none),
  shows the selected option and paints the arrow in that space. A list
  box (multiple, or a size above 1) lays its options out as block rows
  (2px 4px padding), size rows high (4 for multiple), on its first row's
  baseline; a click on a row selects it. A file input is its
  ::file-selector-button (button font at the input's size, 5px after
  it) and a "No file selected." label at least 12em wide. Date, time and
  datetime-local inputs are as wide as their fields and Firefox's button.
  A text field's column is the zero's advance in whole pixels. Baselines
  (`ControlBaseline`): a text field on its text, a textarea on its
  content box's bottom, a themed checkbox or radio 2px above its bottom
  edge. A list box's selected options are highlighted (SelectedItem,
  SelectedItemText; a user agent option:checked rule).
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
- Grid (`Web.Layout.Grid`, `Web.Layout.GridPlacement`, CSS Grid 1): explicit
  tracks from grid-template-columns/rows (lengths, percentages, fr,
  auto, min-content, max-content, minmax(), fit-content(), repeat() with
  counts and auto-fill/auto-fit) and grid-template-areas; calc(), min(),
  max() and clamp() with a percentage are lengths of the container's
  size (auto while it is indefinite, as a plain percentage; they were
  all auto, sized by their content: cnn.com's "minmax(0, 1fr)
  max(340px, 33.33% - 12px)" gave the side column the whole width and
  the 1fr column none, so its headlines lay on top of each other);
  placement (section 8.3 and 8.5) by line numbers (negative from the
  end, adding implicit tracks before the explicit grid), named lines
  (also inside repeat(), and an area's -start/-end lines, "N name",
  span name), spans and area names, the rest by the auto-placement
  algorithm in row or column flow, sparse or dense; implicit tracks
  from grid-auto-rows/columns (the pattern backwards before the
  grid); auto-fill and auto-fit repetitions that fit beside the other
  tracks, empty auto-fit tracks collapsed with their gaps; track
  sizing (fixed, intrinsic from the items' min/max-content
  contributions with spanning items spread and raising the growth
  limits, growth to the limits, fr sharing with the minimum kept and
  the flex fraction from the items under indefinite space, auto tracks
  stretched); columns first, rows from the items laid out at their
  widths; justify/align-self and -items (stretch, start, center, end,
  baseline: items sharing a row's first baseline, the shift counted in
  the row's size), justify/align-content, gaps. A grid's min-content
  and max-content widths are its columns sized under those
  constraints (`GridIntrinsicWidths`). Track sizing lives in
  `Web.Layout.GridTracks`.
  Subgrids (CSS Grid 2 section 9, `Web.Layout.Subgrid`): an item whose
  grid-template-columns or -rows is `subgrid` (line names after it
  name its lines; an automatic span is one track, as in Firefox) has no
  tracks of its own in that axis. Its items are placed in the tracks it
  spans (clamped to them, no implicit tracks) and size its parent's
  tracks as if they were the parent's, with the subgrid's margin,
  border and padding added at the edge tracks and half the difference
  of its own gap (`normal` takes the parent's) at inner lines, nested
  subgrids recursively (depth 16). The parent then gives the subgrid
  its tracks relative to its content box (`GiveTracks`), the subgrid
  is stretched in that axis, and lays out with them. Vertical writing
  modes make no subgrid (they are laid out horizontally).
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

Painting, resources and canvas are in [web-painting.md](web-painting.md);
the tests, webbrowse and the comparisons with Firefox are in
[web-layout-testing.md](web-layout-testing.md).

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

## Not done yet (layout and painting)

A legend in a fieldset that is a flex or grid container, fit-content() and the content keywords for min-width, max-width and
heights, Grid's last-baseline alignment and the
full intrinsic track sizing algorithm, multi-column layout, writing modes and bidirectional text
(rtl only flips text-align), shaping beyond kerning (ligatures, complex
scripts: Arabic draws unjoined), emoji ZWJ sequences and flags (their
parts draw one by one), a collection's face chosen by language (its
first is used), ::first-line and ::first-letter,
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
heights, Grid's last-baseline alignment and the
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
