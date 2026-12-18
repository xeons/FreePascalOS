# JSON, CSS, SVG and XML

<!-- summary: libjson, libcss, libsvg, libxml -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## JSON (libjson)

**libjson** (`userland/lib/json`, units `Json.*`, `libjson.so`) reads
and writes JSON for any program: a strict RFC 8259 parser with options
for what editors and streams write, a document model, a pull reader, a
push parser for text that arrives in pieces, a streaming writer, JSON
Pointer, JSON Patch, JSON Merge Patch, and objects mapped to and from
JSON through RTTI. It needs only libsystem, and every unit builds on
the host too. The JavaScript engine keeps its own JSON object
(`Js.Builtins.Json`); libjson writes Doubles the way it does.

```
  Json.Parsing        ParseJson, TryParseJson, IsValidJson, ParseJsonLines,
                      ParseJsonStream, LoadJsonFile
  Json.Values         TJsonValue (Kind, As*, Get* with defaults, FindPath, Clone,
                      SameValueAs, ToJson), TJsonNull, TJsonBoolean, TJsonNumber,
                      TJsonString, TJsonArray, TJsonObject
  Json.Reader         TJsonReader: Next, Token, StringValue, Number, Depth, Skip,
                      ReadValue; from a string or a stream
  Json.PushParser     TJsonPushParser: Feed, Finish, OnToken, OnDocument, TakeDocument
  Json.Writer         TJsonWriter: BeginObject, Key, Value, BeginArray, EndObject,
                      EndArray, EndContainer; into a string or a stream
  Json.Serialization  JsonValueToText, WriteJsonValue, SaveJsonFile
  Json.Pointer        ParseJsonPointer, ResolveJsonPointer, FormatJsonPointer
  Json.Patch          ApplyJsonPatch, ApplyJsonPatchInPlace
  Json.MergePatch     ApplyJsonMergePatch, CreateJsonMergePatch
  Json.ObjectMapping  ObjectToJson, JsonToObject, TJsonSerializable
=========== inside ==========================================================
  Json.Scanner        the tokenizer everything reads through (resumable)
  Json.TreeBuilder    tokens to values, duplicate keys
  Json.Numbers        exact integers, Doubles with their text, shortest output
  Json.DecimalConversion  decimal digits to the nearest Double
  Json.Escaping  Json.Utf8  Json.TextBuffers  Json.KeyIndex
  Json.ValueTrees (copies, equality)  Json.ValuePaths (dotted paths)
  Json.Options (TJsonReaderOptions, TJsonWriterOptions)  Json.Errors
```

**Reading.** Every reader goes through `TJsonScanner`, which checks
the grammar as the tokens come and keeps the containers it is in on a
stack of its own, a byte per level: nothing recurses per level of the
text, so nesting costs heap, never stack. By default it is strict RFC
8259: one top-level value of any kind (a UTF-8 byte order mark before
it is skipped), UTF-8 checked against the Unicode table of well-formed
sequences (no overlong forms, no encoded surrogates, nothing past
U+10FFFF), \u escapes with surrogate pairs joined and a lone surrogate
refused, no leading zeros, no trailing commas, no raw control
characters in strings. `TJsonReaderOptions` turns on `//` and `/* */`
comments and trailing commas (`JsoncReaderOptions`, as editors'
settings files are written), NaN and the infinities, U+FFFD for lone
surrogates, newline-delimited JSON (a value per line, blank lines
skipped, a value may not span lines), and picks what a duplicate key
does: kept last in the first one's place (the default, as JSON.parse
does), kept first, or an error. Three limits are always on: nesting
(512 by default), the length of a string, a key or a number's text
(64 MiB) and of the whole text (1 GiB). An error is an
`EJsonParseError` with the line, the column in characters (CR, LF and
CR LF each end a line), the byte offset and the reason.

**Pieces.** The scanner takes text whole or appended a piece at a time.
A token cut off at the end of what is there (a string, a number, a UTF-8
sequence, a surrogate pair's second half, a comment, the byte order
mark) is not an error: `Next` answers `jtNeedInput` and leaves the
token's first byte unread, and nothing a token needs is taken until all
of it is there. `TJsonPushParser.Feed` appends and hands every whole
token to `OnToken` and every whole top-level value, built into a tree,
to `OnDocument` (or keeps it for `TakeDocument`); a cut-off token is
scanned again only once the text waiting has doubled, so a long string
fed a byte at a time still costs linear time. `TJsonReader` over a
stream reads in pieces the same way.

**Values.** A container owns what is in it: adding hands a value over,
freeing the root frees the tree, `Delete` and `Replace` free what they
take out and `Extract` hands it back. A value is in one container at a
time (a second `Add` is refused; `Clone` it), a container cannot hold
itself, and freeing a value still in a container takes it out first.
Objects keep their members in order and find keys through a hash table
(seeded per process) once they have more than eight; a deletion or an
insertion in the middle marks the table for remaking at the next
lookup. Freeing, `Clone`, `SameValueAs` and writing walk the tree with
lists of their own, so a tree a million levels deep is safe. Getters
take a path, a JSON Pointer (`/servers/0/name`) or dotted
(`servers[0].name`), and a default for a missing value or one of
another kind.

**Numbers.** An integer that fits Int64 or UInt64 stays exact (UInt64
only past Int64's range). Anything else is a Double and keeps the text
it was read from, which the writer prefers: a big integer, a long
decimal, `1.0` or `1e400` (+Infinity) are written back as they came;
`-0` is a negative zero. Text past 10^310 or under 10^-330 is decided
by its order of magnitude; otherwise `Json.DecimalConversion` gives
the nearest Double, ties to even, for every input (Val read into an
Extended and rounded twice, one unit off about once in ten thousand
long numbers): one exact multiplication or division when the digits
and the power of ten are exact Doubles, an exact 128-bit product or
quotient for up to 19 digits with an exponent within 27 of them, big
integers otherwise (800 significant digits kept, the rest a sticky
digit), and the result built from its bits so that nothing traps. The
same reading checks the writer's shortest form. Doubles are written in the shortest form that reads back
exactly, laid out as JavaScript's Number::toString lays it out (the
search libjavascript uses, from the runtime's 17 correctly rounded
digits), except that -0 stays `-0`. Numbers compare by value, so `1`,
`1.0` and `1e0` are equal.

**Writing.** `TJsonWriter` keeps only the stack of open containers and
refuses what would not be JSON: a value where a key belongs, a key in
an array or after a key, an end that does not match, an object ended
after a key, a second top-level value (unless line-delimited, a value
per line), NaN or an infinity (unless allowed), text that is not
UTF-8. Output is compact or indented (`Pretty`, `Indent`), with
escapes for everything past ASCII, or for `/`, `<`, `>`, `&`, `'`,
U+2028 and U+2029 for text inside HTML; `SortKeys` orders the members
of objects written from values. Strings escape what libjavascript's
JSON.stringify escapes, the short forms where JSON has them.

**Pointer, patches, mapping.** `Json.Pointer` is RFC 6901, the URI
fragment form included. `ApplyJsonPatch` (RFC 6902) applies add,
remove, replace, move, copy and test to a copy, so a patch applies
whole or not at all. `ApplyJsonMergePatch` is RFC 7396, and
`CreateJsonMergePatch` makes the patch between two documents. Both
walk with lists rather than recursion. `Json.ObjectMapping` maps
published properties by name, as fpjson's streamer does: integers of
every size, floats, booleans, characters, every kind of string,
enumerations by name, sets as arrays of names, TDateTime as ISO 8601
text, dynamic arrays of all of these (arrays of arrays and of objects
too), objects inside objects, TStrings and TCollection. Reading fills
the object that is there; a nil object of a `TJsonSerializable` class
(whose constructor is virtual) is made. Records are not mapped: Free
Pascal 3.2 keeps no names for their fields.

**On the system.** `jsonformat` (`/bin/jsonformat`) checks JSON and
prints it indented or compact, with sorted keys, escapes, a value a
pointer names, or line-delimited values; errors give the file, the
line and the column. A coretest line runs it.

**Tests.** `make json-test` (tools/JsonTest) builds libjson on the host
with range checks: the strict grammar, error positions, every option,
the limits (a million open arrays refused; a million levels read with
the limit raised, then written, copied, compared and freed), the
document model and ownership, ten thousand keys, getters and paths,
the writer and its misuse, round trips, numbers (1e400, -0, 2^53+1,
UInt64's largest, the largest Double and just past it, 5e-324,
thousands of digits, twenty thousand random Doubles written and read
back), the pull reader over a stream giving a byte at a time, the push
parser fed a byte at a time and in random pieces, four thousand
damaged documents (only ever refused, and the push parser agreeing),
RFC 6901's, 6902's and 7396's examples, and RTTI mapping both ways.
When they have been downloaded (never into the tree), it also runs
nst/JSONTestSuite's `test_parsing` files from
`~/Downloads/sources/JSONTestSuite` (`JSON_TEST_SUITE`): every `y_`
file accepted and every `n_` file refused, whole and pushed a byte at
a time, and what each `i_` file gets listed in the output; and the
json-patch test suite from `~/Downloads/sources/json-patch-tests`
(`JSON_PATCH_TESTS`).

## Style engine (libcss)

libcss (`userland/lib/css`, units `Css.*`, `libcss.so`) is the style
engine of the web platform: CSS syntax, selectors, values, the property
table, style sheets, media queries, the cascade and computed styles. It
depends on libsystem only and knows no document model: it sees elements
through an adapter the host implements (libweb for its DOM, the tests
for a toy tree). `cssdump` (`/bin/cssdump`) parses style sheets with it
and prints them back normalized.

**Atoms and the element adapter.** Every name the engine compares is an
atom of one process wide table (`Css.Atoms`): a LongWord, interned once,
never freed, with its ASCII lowercase atom at hand. The table is seeded
with the keywords of `Css.Keywords` in enum order, so a keyword's atom is
its ordinal and keyword tests compare integers; a keyword's spelling
comes from its identifier (`kwInlineBlock` is `inline-block`). A host
refers to elements by opaque handles (`TCssElement`, any pointer) and
implements one `TCssElementAdapter`: local name and namespace (atoms),
whether it is an HTML element in an HTML document (case-insensitive
names and some attribute values), id and classes (atoms), attribute
lookup (by namespace and name, and by index for `[*|x]`), element-only
navigation (parent, previous and next sibling, first and last child),
`:empty`, the root, the state flags (`TCssElementState`: hover, active,
focus, focus-visible, focus-within, link, visited, target, checked,
disabled, enabled, placeholder-shown, open, modal and the others), the
language and direction, the quirks mode, and the parsed style attribute
and presentational hints (declaration blocks the host keeps). The
cheapest arrangement, the one libweb is meant to use, is to intern the
DOM's element and attribute names, ids and classes in libcss's table:
the adapter then returns stored integers and the engine allocates
nothing per element.

**Syntax.** The tokenizer follows CSS Syntax Level 3 exactly on UTF-8
(preprocessing, escapes decoded, every byte from 0x80 up an ident code
point, numbers with their integer flag and sign). A token list is one
dynamic array ending in EOF, in which every opening bracket and function
token knows the index of its closer: a component value is a token or a
range, skipping one is a jump, and the parsers walk `TCssTokenCursor`
ranges without building trees of component values. `Css.Parser` has the
rule and declaration algorithms with their error recovery, the @import
and @namespace ordering rules, and CSS Nesting: in a style rule's block
"ident : ..." is tried as a declaration and re-read as a nested rule
when its value holds a {} block among other things; declarations after
a nested rule become a nested declarations rule (they behave like "&").
The parsers recurse where the grammar nests (blocks in blocks, :is() in
:is(), calc() in calc(), @supports, media and container conditions in
parentheses); past `CssNestingLimit` (128, in `Css.Tokens`) the deeper
part is dropped as invalid, so a hostile sheet cannot exhaust the stack.
The object model (`Css.Stylesheets`) has style rules with child rules,
@media, @supports (decided when parsed), @container (evaluated in the
cascade, below), @layer blocks and statements, @import (the host
loads the sheet and hangs it on the rule), @namespace, @font-face (its
descriptors parsed, unicode-range from the source text), @keyframes,
@page and @property. Each serializes as CSSOM says; `Css.Serialization`
escapes identifiers, strings and numbers and writes token runs back
with the comments that keep tokens apart.

**Selectors.** Selectors Level 4 (`Css.Selectors`, `Css.SelectorParser`):
type and universal selectors with namespaces, id, class, attribute
selectors with all operators and the i/s flags, every pseudo-class of the
level (state ones from the adapter's flags; structural ones including
`:nth-child(An+B of S)` and the -of-type family; `:is`, `:where`
(forgiving), `:not`, `:has` with relative selectors, `:lang` with
wildcards, `:dir`, `:root`, `:scope`, `:empty`), the pseudo-elements
::before ::after ::marker ::placeholder ::selection ::first-line
::first-letter ::backdrop ::file-selector-button (unknown ::-webkit-
ones are valid and never match), the four combinators and the nesting
selector '&'. A complex selector keeps its compounds right to left;
specificity is (a, b, c) packed in ten bits each. Matching
(`Css.SelectorMatching`) starts at the subject and walks left; a failure
says how far back to restart (later sibling, closest descendant, or
give up), the WebKit/Servo scheme, so descendant combinators do not
backtrack quadratically. Sibling positions for `:nth-*` are cached per
element. `:has` searches the subtree or following siblings of its
element.

**The bloom filter and the rule index.** While a tree is styled
top-down, the names (lowercased local name, id, classes) of the
ancestors are counted in a 4096 entry counting bloom filter
(`Css.BloomFilter`, two 12 bit hashes per name). Each selector carries
up to four hashes of names its ancestor compounds need; a selector one
of them is missing for is rejected without touching the tree. The rule
index (`Css.RuleIndex`) holds every style rule selector that applies in
the current environment (its @media, @supports and @import conditions
hold), hashed by the subject compound's id, else class, else type, else
into the universal list; an element is matched only against its id's,
classes' and type's buckets and the universal one. The index also ranks
cascade layers (per origin, by first declaration, sublayers before the
layer's own rules, unlayered last; anonymous layers are unique) and
collects @keyframes, @font-face and @property rules.

**Values and the property table.** Specified values (`Css.Values`) are
immutable reference counted nodes: keyword, number, integer,
percentage, dimension (every unit of Values 4: absolute, font-relative,
viewport including s/l/d variants, container, angles, times,
frequencies, resolutions, fr), color, string, URL, custom identifier,
math function, list (space, comma or slash), function (gradients,
transforms, counters, attr(), basic shapes ...), and the raw tokens of
a value that still has var() (and of custom properties). Math functions
(`Css.Calc`) are full Values 4: calc, min, max, clamp, round, mod, rem,
abs, sign, the trigonometric and exponential functions, the constants;
the tree is type-checked with exponents per base type and simplified
(like units combined, absolute units made canonical, number-only
functions computed). A top-level result is censored (Values 4, 10.9):
NaN is 0 and +/-infinity the largest finite length (17895697 px, what
Firefox lays out): a player whose aspect ratio a script set to NaN
(`calc(var(--ratio) / 1 * 100%)`) laid YouTube's whole primary column
out at a NaN height. Colors (`Css.Colors`, `Css.ColorParser`) are CSS
Color 4 and 5: named, hex, rgb/hsl (legacy and modern syntax), hwb, lab,
lch, oklab, oklch, color() in every predefined space, color-mix() (with
hue methods, premultiplied), currentcolor and the system colors (a
light and a dark table the host can replace); conversions go through
CIE XYZ with the specification's matrices, and drawing gets sRGB
clipped to the gamut. Images (`Css.Images`) are url(), image-set() and
linear, radial and conic gradients (repeating too, with an
interpolation color space), checked and kept as typed function values;
`Css.Transforms` checks every transform function.

The property table (`Css.PropertyIds`, `Css.PropertyTable`) has one row
per property: about 220 physical longhands, 34 logical ones, 55
shorthands and `cpCustom`. A row gives the group the computed value
lives in, the initial value as text (parsed once with the property's own
grammar), the grammar, how the value is computed and how it animates.
A property's name comes from its identifier. Grammars are table driven
(`Css.Grammar`): alternatives of keywords and basic types
(`<length-percentage+>` is non-negative), keyword sets in braces, comma
lists with a leading '#', or `@name` for a routine of the value parsers
(`Css.BoxParsers`, `Css.GridParsers`, `Css.TextParsers`: display in its
full multi-keyword syntax, sizes with fit-content(), the alignment
values, track lists with repeat() and line names, template areas
checked to be rectangles, grid lines, font families, shadows, cursors,
content and counters, easing functions, filters, clip paths, background
layers and the rest). `Css.Shorthands` expands margin, padding, inset,
every border shorthand (physical and logical), border-radius with its
slash, border-image, outline, background (layers), background-position,
font (system fonts too), font-variant, flex, flex-flow, grid,
grid-template (both forms), grid-row/column/area, gap, place-*,
overflow, list-style (with its 'none' rule), text-decoration, transition,
animation, columns, column-rule and container; what a shorthand leaves
out gets its initial value, and `all` takes the CSS-wide keywords.

**Declarations.** A declaration block (`Css.Declarations`) is an array
of small records (property, importance, the shorthand it came from,
custom property name, value). Shorthands are stored as their longhands;
serialization folds them back where the shorthand can be written (box
sides, pairs, border sides, flex, grid lines, and any shorthand whose
longhands all came from one var() value). A later declaration of a
property replaces an earlier one, except that a normal one does not
replace an !important one.

**The cascade.** For an element (or one of its pseudo-elements) the
engine collects the matching rules' blocks, the presentational hints
and the style attribute. Each block takes part with its normal and its
important declarations, ordered as Cascade 5 says: origin and
importance (user agent, user, author normal; author, user, user agent
important), element-attached declarations over rules, cascade layer
(later wins for normal, earlier for important; presentational hints
below every author layer), specificity, order of appearance. Walking
them from the highest priority, the first declaration of a property
wins; `revert` skips the rest of its origin, `revert-layer` the rest of
its layer. Writing mode and direction are cascaded first so that
logical properties are mapped to the physical ones in the same pass.
Custom properties cascade by name.

**Computed styles.** A computed value (`Css.ComputedValues`) is a 24
byte record: kind, keyword, px and percent as singles (or a 16 bit per
channel sRGB color), and a reference to a value tree for what does not
fit. Lengths are made absolute: em against the element's font size (the
parent's for font-size), rem against the root's, ex, ch, cap and ic as
fractions of the em, lh and rlh, viewport units against the media
environment, container units falling back to the small viewport.
Percentages stay until layout gives a basis (`ResolveComputed`), and a
calc() that is not px plus percent (min(10px, 5%)) stays a calculation
with px leaves. currentcolor stays except in `color`, font-weight's
bolder and lighter follow the parent, line-height in units becomes a
length, border, outline and column-rule widths snap to device pixels and
are 0 when their style is none or hidden, display is blockified for
floats, absolutely positioned boxes, the root and the children of flex
and grid containers (`BlockifiesChildren` on the parent's style: also
through display: contents, and for a -webkit-box that does not clamp
lines; a change of it restyles the children), overflow-x's or
overflow-y's visible or clip becomes auto or hidden when the other axis
scrolls, and a float is none
when the box is absolutely positioned. var() is substituted before
anything is computed: custom properties are resolved in dependency
order with cycle detection (a property in a cycle is invalid; one that
refers to it uses its fallback), env() knows the safe-area and titlebar
variables (the host can set them), a value that fails after
substitution is invalid at computed-value time and acts as unset, and a
shorthand with var() is expanded once its tokens are known. Registered
custom properties (@property) can be non-inherited and give initial
values. A style serializes any property (`SerializeProperty`, what
getComputedStyle answers): a logical longhand as its physical one in
the style's writing mode and direction, a shorthand from its longhands
when they can be written as it (the box sides, pairs, a border side,
flex), else as their common value or empty.

Computed values are stored in style structs (`Css.StyleStructs`): one
reference counted block per property group, like Gecko's and Servo's
(font, inherited text, inherited box, inherited user interface, lists,
inherited table; box, position and sizing with flex and grid, margins,
padding, borders, outline, backgrounds, effects, text decoration,
generated content, table, columns, user interface, animations). A group
is all inherited or all not, so a child inherits a group by taking its
parent's pointer; a group nothing was declared for is the shared
initial struct; every rebuilt struct is interned in the struct cache, so
elements with equal values in a group share one struct. A computed
style (`Css.ComputedStyle`) is a pointer per group, the custom property
set (shared with the parent when the element declares none) and its
pseudo-element. Custom property sets (`Css.CustomProperties`) are
layered, as Stylo shares its maps: a set made for an element that
declares variables holds only its differences from a flat set below it
(the parent's, or the one the parent is layered over; a removed name is
a tombstone) and is flattened past 32 differences, so pages with
hundreds of variables on the root do not copy them for every element; a
set equal to its parent's is the parent's, and registered (@property)
properties that do not inherit keep the parent's set when it already
has their initial values. A var() declaration's substituted and parsed
value is remembered per declaration, custom property set and longhand
(`Css.SubstitutionCache`), since a shared set meets the same declaration
over and over.

**The style engine.** `TCssStyleEngine` (`Css.StyleEngine`) keeps the
sheets (the HTML user agent sheet of the HTML Standard's rendering
section, its quirks mode additions in quirks mode, user sheets and the
document's author sheets, which stay the host's), the media environment
(`TCssMediaEnvironment`: viewport in CSS pixels, resolution from the
system's DPI scale, color scheme, motion, transparency and contrast
preferences, forced colors, hover and pointer, scripting, color gamut,
dynamic range, update; set by the host), the rule index, the struct
cache and the style sharing cache. `ResolveStyle(Element, ParentStyle)`
gives a new reference; `ResolvePseudoStyle` gives nil when no rule
targets the pseudo-element; `StyleTree` styles a subtree top-down with
the bloom filter (`AnonymousStyle` gives an anonymous box's style:
inherited values from the parent, initial ones for the rest; hosts
walking themselves call PushAncestor and
PopAncestor). Elements with the same parent style that match the same
rules, with no style attribute or presentational hints and no attr()
in their declarations, get the same computed style from the sharing
cache without cascading again. An element's own pass notes the
candidates of pseudo-element rules, and its ::before, ::after and
::marker resolved right after take them from there instead of asking the
index again. The adapter gives an element's classes as a run of atoms
(`Classes`), read without copies by matching, the index and the bloom
filter. `TreeChanged` forgets sibling positions and shared styles;
`Invalidate` rebuilds the index (sheets changed, media changed).
`NameInvalidation` answers what a class, id or attribute change can
restyle (`Css.NameInvalidation`, built with the index like the state
dependencies: each name with where its selectors have it - the subject,
left of descendant or child combinators, left of sibling combinators;
in complex :is()/:not() arguments all three, under :has() or an
:nth-*(... of S) everything).

Media queries (`Css.MediaQueries`) are Level 4 and 5: media types, not
and only, and/or/not conditions, the range syntax (`400px <= width <
700px`), min-/max- prefixes, and the features width, height,
aspect-ratio, device-*, resolution (with `infinite`),
-webkit-device-pixel-ratio, orientation, color, color-index, monochrome,
grid, prefers-color-scheme, prefers-reduced-motion,
prefers-reduced-transparency, prefers-reduced-data, prefers-contrast,
forced-colors, inverted-colors, hover, any-hover, pointer, any-pointer,
scripting, display-mode, color-gamut, dynamic-range, update, scan and
overflow-*; evaluation is three-valued and an unknown feature is false
at the top. em in a query is the environment's initial font size.
Prefixed spellings sites still use work: -webkit-min/max-device-pixel-ratio,
min--moz-device-pixel-ratio, -webkit-transform-3d, video-dynamic-range.

**Container queries** (`Css.ContainerQueries`). Rules inside @container
are indexed with their innermost @container (the outer ones through the
parent chain), and the cascade checks them after the selector matches:
the query container is the nearest ancestor (for a pseudo-element, its
originating element first) whose container-name has the rule's name and
whose container-type answers the condition (size for both axes,
inline-size for the inline one; any element for style()). Size features
are those of media queries plus inline-size and block-size, from the
container's content box through the adapter's `ContainerSize`, em
against the container's font size; `style(--x: v)` compares the
container's custom property, `style(--x)` asks it is set; scroll-state()
is false. Styles that depend on a container are kept out of the sharing
cache. cq* units resolve against the nearest size containers (the small
viewport without one). Before the first layout no size query holds:
libweb notes each size it tells (in the node data), and after a layout
styles again the subtrees of containers whose size changed, up to three
rounds per update (`TDocumentLayout.RestyleChangedContainers`).

**Memory.** On the test's synthetic page (1767 elements, the user agent
sheet and a typical author sheet) the engine makes 44 distinct computed
styles (40 elements per style; 1723 of the elements come from the
sharing cache), 66 distinct structs (each used by 13 styles), about 17
bytes of computed style per element; a style with nothing shared would
be 5480 bytes. libcss.so is about 0.9 MB.

**Tests.** `make css-test` (tools/CssTest) builds libcss on the host and
checks tokenizer cases, parse-and-serialize round trips of values,
shorthands and style sheets, specificity, matching against a small tree
through the test adapter (with and without the bloom filter, quirks
mode), cascade order with origins, layers, !important, the style
attribute and revert, computed values (em, rem, %, calc, var() with
fallbacks and cycles, viewport units, border snapping, blockification),
the user agent sheet, media query evaluation, @supports, color
conversions against answers computed by `make-color-vectors.py` from
the primaries and white points (not from the matrices libcss uses), and
memory and sharing on the synthetic page, which it reports. coretest
runs cssdump on three inputs in the system.

**At-rules and newer features.** @scope (with :scope and an implicit
scoping root, limits, nesting), @starting-style (the style a transition
starts from when an element first gets a style), @counter-style (every
system, ranges, pads, negatives, fallbacks; list markers and counter()
use it), @font-palette-values and @font-feature-values (kept in the
object model) are parsed and applied. attr() works in any property,
typed (type(<length>), units) or as a string. Relative colors whose
origin needs the element (currentcolor, a system color, light-dark(),
another such relative color) are kept as written and resolved when
computed. The legacy WebKit gradients (-webkit-linear-gradient and its
radial and repeating forms, -webkit-gradient()) are read as the standard
gradients. The monospace family's medium size is 13px: sizes from
font-size keywords, and em and percentages of them, follow the family.
Many longhands are parsed and computed for scripts and @supports but
not used by layout or painting yet: break-*, zoom, offset-*, shape-*,
ruby-align, math-*, the SVG geometry and filter properties and the
timeline names.

**Not done yet.** :visited is matched from the adapter's flag, with no
privacy split of styles; zoom, motion paths and fragmentation breaks
are not laid out or drawn (anchor positioning, ruby and emphasis marks:
docs/architecture/web-layout.md); gamut mapping is clipping; computed colors are
16 bit sRGB; the cascade's sort is an insertion sort (fine for the
dozens of rules that match one element). The Firefox comparison below
lists the gaps by category.

### libcss compared with Firefox

Measured, not guessed: Firefox 160 headless over Marionette
(`scripts/firefox_reference.py`) answered 34611 probes (each property's
initial value and inheritance from InspectorUtils; representative and
edge values per property, specified and computed serializations;
selectors parsed and matched against a fixed tree; style sheets with
every at-rule; media and @supports conditions), libcss answered the same
probes through the css-test adapter, and the answers were diffed. The
property list was cross-checked with Firefox's property tables in its
style system sources (read for behaviour only, nothing translated).

Gaps now, after the second round of fixes (after the first round, then
before any, in brackets), by category:

| Category | Count | What dominates |
|---|---|---|
| missing-longhand | 26 [127, 130] | -moz-box-* and other -moz- longhands, animation-range-*, contain-intrinsic-block/inline-size, overflow-block/inline, position-area, position-try-fallbacks, text-box-*, font-variant-alternates |
| missing-shorthand | 8 [23, 25] | all, animation-range, offset, position-try, scroll-timeline, view-timeline, text-box, -moz-appearance |
| missing-alias | 8 [8, 82] | rare -webkit-/-moz- spellings |
| inherited-differs | 0 [0, 2] | |
| initial-differs | 7 [22, 22] | min-width/min-height auto (Firefox reports 0px without a box), justify-items legacy, word-spacing normal, position-anchor |
| value-rejected | 138 [773, 853] | font-variant and vertical-align edge values, cursor, anchor(), symbols(), progress(), -moz-* keywords |
| value-overaccepted | 39 [36, 35] | grammars looser than the spec (new longhands with simplified grammars) |
| specified-serialization | 210 [1527, 1451] | gradient spellings (stops doubled, defaults left out), step-start/step-end as steps(), quoted animation names, background-size auto |
| computed-differs | 1030 [2148, 2089] | sizes without a box (getComputedStyle outside layout), ch/lh/ex metrics, lab/lch/color() kept as written by Firefox, shorthands of the new longhands; more properties are compared than before |
| selector-validity | 5 [25, 25] | :target-within (dropped by Firefox), :host-context, p::before:hover, ::after::marker |
| sheet-rule-count / -serialization | 5 / 5 [14 / 54] | @position-try, @-moz-document, @import of a missing sheet (Firefox's side); @font-face descriptor order |
| media-matching / -serialization | 4 / 5 [4 / 5, 8 / 5] | environment differences only |
| supports-differs | 16 [24, 31] | the values and selectors above |

Fixed by the audit: container queries and cq units; light-dark();
relative colors; color-mix()/light-dark() inside shadows and gradients;
the -webkit-/-moz- property aliases sites use (82 to 8); legacy keywords
(overflow: overlay, writing-mode lr/tb/tb-rl, SVG pointer-events
spellings); white-space and text-wrap as shorthands of
white-space-collapse, text-wrap-mode and text-wrap-style; percentages
in rgb() rounding like Firefox; prefixed pixel-ratio queries;
@supports font-format() and at-rule().

Fixed by the second round: shorthand serialization (background, border,
font, animation, transition, mask, grid-area and the rest); specified
colors keeping their spelling and numbers at 6 significant digits;
getComputedStyle's resolved values (px from layout, matrix(), positions
as percentages); background-clip: text, -webkit-text-fill-color and
-webkit-text-stroke, painted; scroll-margin, scroll-padding,
scroll-snap-* (the web view snaps its scrolling) and
overscroll-behavior (which stops scroll chaining); the at-rules, attr(),
legacy gradients and relative colors above; ::highlight(),
::target-text, ::details-content, ::cue, ::view-transition* and the
media state pseudo-classes (valid, never matching), the old -moz-
spellings, :has() inside :has() invalid; keyframe selectors with
timeline ranges (entry 0%), @page size and margin boxes, @property
needing an initial-value; and the longhands above. The ranked remainder
is in TODO.md.

## SVG (libsvg)

libsvg (`userland/lib/svg`, `Svg.*`) draws SVG 2 documents with
libdrawing. One renderer serves both uses: an SVG file shown as an
image (an `<img>`, a CSS `url()`, a favicon, the image viewer), parsed
and styled by libsvg itself, and inline `<svg>` in HTML, whose DOM
libweb copies into libsvg's nodes with the styles it computed.

**Documents.** `Svg.Xml` reads the XML (UTF-8, UTF-16 by its byte order
mark; comments, CDATA, processing instructions; a doctype whose
internal subset declares general entities, expanded with limits on
depth and size; namespaces with prefixes in scope; a root without a
namespace taken as SVG) into `TSvgNode`s (`Svg.Nodes`): elements with
their kind (from the name in the SVG namespace; others are not drawn),
attributes, text, the computed style and, for an embedder, its own
node. Malformed XML keeps what came before the error. `Svg.Styling`
styles a file with libcss: an element adapter over the nodes, the
`<style>` sheets, the style attribute, and the presentation attributes
(`Svg.Presentation`, shared with libweb: fill, stroke-width, font-size
... as declarations below every author rule, a bare number allowed
for lengths) as presentational hints. libcss knows SVG's painting
properties (fill, fill-rule, fill-opacity, stroke, stroke-width,
-linecap, -linejoin, -miterlimit, -dasharray, -dashoffset,
-opacity, clip-rule, text-anchor, paint-order, stop-color,
stop-opacity, vector-effect). `TSvgDocument` (`Svg.Document`) keeps the
tree, the elements by id, the natural size (the root's absolute width
and height, the viewBox's ratio), the pictures its `<image>`s refer to
(`Svg.ImageReferences`: data: URLs, decoded by libimage, SVG
included), how to restyle content a `<use>` instantiates (the styler
resolves it again with the use's style as the parent, as SVG 2's shadow
trees inherit from their use) and where its text's glyphs come from
(`Svg.Fonts`: the system's DejaVu Sans and Sans Mono, bold from 600,
read once under a lock, for files; libweb's font matching for inline
SVG). An embedder may also resolve ids the tree does not have.

**Rendering** (`Svg.Renderer`): a walk from the root with the current
transform, the viewport (percentages) and the parent's style.
display: none skips a subtree, visibility: hidden an element's own
painting; transform attributes compose. Shapes (`Svg.Geometry`: rect
with rx and ry, circle, ellipse, line, polyline, polygon, path with
the whole path data grammar, `Svg.PathData`) fill under their fill-rule
and stroke with every stroke property (non-scaling strokes in device
space), in paint-order, each with a colour (currentColor resolved), a
linear or radial gradient (gradientUnits, gradientTransform,
spreadMethod, the attributes and stops inherited along href; a
bounding-box gradient on a flat shape draws nothing) or a pattern
(patternUnits, patternContentUnits, patternTransform, viewBox, href;
the tile drawn at the device's resolution), or the paint's fallback
colour. Text (`Svg.Text`) lays out text, tspan, a and textPath (as a
tspan) with x, y, dx, dy and rotate lists, white space collapsed,
text chunks anchored by text-anchor, kerning, letter- and
word-spacing, and slants italic type without an italic face; its glyph
outlines are filled and stroked as paths. `<image>` draws its picture
by preserveAspectRatio, sampled between pixels (pixelated on request),
an SVG picture drawn again at the size shown. Groups, `<a>` and the
first suitable child of `<switch>` draw their children; nested `<svg>`
and a `<use>` of a symbol open a viewport (viewBox and
preserveAspectRatio; clipped to its rectangle when the transform keeps
it one); `<use>` draws its target restyled under it, refusing cycles.
opacity below 1 (unless a shape paints only one of fill and stroke,
which then takes it), clip-path and mask draw the element into a
layer the size of its bounds, put down through the union of the clip
path's children's coverage (clipPathUnits, clip-rule, a clip path's
own clip path) and the mask's luminance (maskUnits,
maskContentUnits, its region; mask-type alpha). Symbols, defs, paint
servers, clip paths and masks draw nothing themselves.

**Filters** (Filter Effects 1): an element whose filter is one url()
naming a filter element draws into a layer over the filter region
before its clip, mask and opacity, and the layer is filtered there.
`Svg.FilterBuilder` turns the filter element into a graph
(`Svg.FilterGraphs`) for a bounding box: filterUnits place the region
(objectBoundingBox -10%/120% by default), primitiveUnits the
subregions and lengths (user space percentages are of the viewport), a
subregion defaults to the union of its inputs' (else the region), and
in/in2/result become indices. It reads the elements through a
`TFilterElementSource` (`Svg.FilterSources` for libsvg's nodes,
`Web.Paint.FilterReferences` for libweb's DOM), so the same builder
serves CSS filter: url(). Evaluation works on premultiplied float
images over the region at the device scale, in linearRGB or sRGB per
color-interpolation-filters: feFlood, feOffset, feGaussianBlur (three
box blurs), feColorMatrix, feComponentTransfer, feComposite, feBlend,
feMerge, feMorphology, feTile, feDropShadow, feDisplacementMap and
feConvolveMatrix; feImage, feTurbulence and the lighting primitives
give transparent black. Tainting: a flood, shadow or lighting colour
that uses currentcolor (and a CSS drop-shadow() in currentcolor before
the url()) taints what it makes, and a tainted map displaces nothing.
A shape with no geometry is not drawn even through a filter.

**As an image** (`Svg.Images`): `TSvgImage` is a scalable image over a
document; its natural size is the root's width and height, a missing
one following the viewBox's ratio, and without either CSS's default
300 x 150 (the ratio contained in it). Drawn at another size, the
viewport stretches over it and a root with a size but no viewBox
scales as if its viewBox were 0 0 width height, as browsers draw SVG
images. Its codec in libimage's registry recognizes SVG by content
(the first element is svg, after any declaration, comments and
doctype). Inline SVG makes its images deferred: drawn only when
painted, at the size shown.

**Not done yet.** Markers; text along a textPath's path, text
decorations, vertical text and bidirectional reordering; feImage,
feTurbulence and the lighting filter primitives, kernelUnitLength and
filter lists of more than one url() on SVG elements;
SVG animation (SMIL) and CSS transforms or animations on SVG elements;
external references (other files' elements, `<image>` of other URLs);
foreignObject's HTML; gzip-compressed files (.svgz served without
Content-Encoding); `context-fill`/`context-stroke`; miter-clip and
arcs joins are miters.

**Tests.** `make svg-test` draws small documents and probes the pixels
each feature decides (179 checks: shapes, path data with arcs and
implicit commands, fill rules, caps, joins, miter limits, dashes,
paint order, transforms, viewBox and preserveAspectRatio, nested
viewports, group and paint opacity, currentColor, the cascade with
sheets, style attributes and presentation attributes, use and symbols
with inheritance from the use, gradients and their spreads and
inheritance, patterns, clips, masks, text and its anchors, images
from data: URLs including SVG ones, entities and namespaces) and checks
natural sizes, renderings at other sizes and the sniffing. `SvgTest
FONTS IN.svg OUT.png W H` draws a file for looking at.

## XML (libxml)

libxml (`userland/lib/xml`, `Xml.*`) is the general XML library for any
program, in the spirit of libxml2: XML 1.0 (Fifth Edition) and
Namespaces in XML 1.0 read by a conforming parser (non-validating by
default, validating against the DTD on request) through three
interfaces over one core, and written by a streaming writer, as the DOM
serialized, or in canonical form; XPath 1.0 over the DOM. It needs only
libsystem, builds on the host too, and `xmltool` uses it.

```
  Xml.Reader        TXmlReader: Read, NodeType, Name, LocalName, Prefix,
                    NamespaceUri, Value, Depth, IsEmptyElement, attributes,
                    LookupNamespace, Skip, ReadSubtree, ReadInnerXml/OuterXml
  Xml.Sax           TXmlSaxHandler (virtual methods), TXmlSaxParser
  Xml.Dom           TXmlDocument, TXmlElement, TXmlAttribute, TXmlText, TXmlCData,
                    TXmlComment, TXmlProcessingInstruction, TXmlDocumentType,
                    TXmlDocumentFragment; navigation, editing, namespace lookup
  Xml.DomBuilder    ParseXmlDocument/Stream/File, TXmlDomBuilder (push)
  Xml.Writer        TXmlWriter: StartDocument, StartElement(NS), Attribute(NS),
                    Text, CData, Comment, ProcessingInstruction, Raw, EndElement
  Xml.Serializer    SerializeXml, SaveXmlToStream/File (compact or indented)
  Xml.Canonical     CanonicalizeXml: Canonical XML 1.0, Exclusive C14N
  Xml.XPath         TXPathEvaluator, TXPathExpression (with Xml.XPath.*)
=========== the core ========================================================
  Xml.Parser        TXmlParser: Feed, FinishInput, NextEvent (Xml.Events)
  Xml.Tokenizer     the lexical layer: tokens of the top input frame
  Xml.DtdParser     markup declarations, parameter entities, conditional sections
  Xml.Validation    the validity constraints of the content
  Xml.ParserContext entity accounting, external loading, attribute normalization
  Xml.Input         the stack of input frames (document, subsets, entities)
  Xml.Encodings     encoding detection and decoding to UTF-8
=========== shared ==========================================================
  Xml.Options  Xml.Limits  Xml.Resolvers  Xml.Errors  Xml.Dtd  Xml.ContentModels
  Xml.Namespaces  Xml.Declarations  Xml.Characters  Xml.NameMaps  Xml.Escaping
```

**One core.** `TXmlParser` is pushed bytes (`Feed`, as they come from a
file or a socket; `FinishInput` at the end) and asked for events
(`NextEvent`: an event, "need more input", or the end). The pull reader
asks it for events one by one (from a string, from a stream it reads
in chunks when the parser needs them, or pushed with `CreatePush`, where
`Read` answers False with `NeedsInput`); SAX hands each event to a
handler's virtual method (namespace declarations as
`StartPrefixMapping`/`EndPrefixMapping` around their element); the DOM
builder makes nodes of them. Text is one event across references,
character references and entity boundaries; white space in element
content (by the DTD) is its own kind (`xevWhitespace`, the reader's
`xnkWhitespace`, SAX's `IgnorableWhitespace`). Every string handed out
is UTF-8.

**The tokenizer** (`Xml.Tokenizer`) reads the top frame of the input
stack and hands out lexical tokens: character data, a character
reference (decoded and checked), an entity reference by name, a start
tag with its attributes as written, an end tag, CDATA, a comment, a PI,
the XML declaration, a whole document type declaration with its
internal subset as text. It checks only what is lexical (names, the
syntax of each markup, "--" in comments, "]]>" in text, "<" in values)
and knows nothing of trees, namespaces or DTDs. When a growing frame
ends inside a token it answers "need more input" and leaves the
position at the token's start (long comment, PI and CDATA searches
resume where they stopped), so push parsing gives the same tokens in
chunks of any size. It was made so that the browser's
`Web.Xml.Parser` (whose script pausing is a loop over tokens) and
libsvg's lenient `Svg.Xml` could later be built on it instead of
their own scanners; neither uses it yet.

**Well-formedness.** The parser keeps the document's structure (the
XML declaration only at the very start, one document type before one
root, nothing but comments, PIs and white space around it, matching end
tags, elements that begin and end in the same entity, no attribute
twice) and refuses anything else with `EXmlError`: its kind
(not well-formed, namespace, invalid, encoding, limit, resource, usage,
XPath), the line and column (in characters, at the token that is wrong;
inside an internal entity's text, at the reference; inside an external
entity, there with its system identifier) and the reason. Namespaces:
xmlns declarations in scope per element, prefixes resolved, QNames
checked, "xml" bound only to its namespace and nothing else to it,
"xmlns" never declared, no `xmlns:p=""` (1.0), no two attributes with
one expanded name, no colons in entity names, PI targets and notation
names; `Options.Namespaces := False` reads documents that are only XML
1.0.

**Encodings.** `Xml.Encodings` finds the encoding as appendix F says: a
byte order mark (UTF-8, UTF-16 either way), else the first four bytes
(UTF-16 without a mark by its "<?", UCS-4 and EBCDIC recognized and
refused as unsupported), then the encoding declaration read in that
family. UTF-8, UTF-16LE/BE, ISO-8859-1, US-ASCII and windows-1252 (with
their usual aliases) are decoded; any other name is refused with a
message naming it; a declaration that contradicts the bytes (UTF-16
declared without a mark, a UTF-8 mark with ISO-8859-1 declared) is an
error. Decoding normalizes line breaks and checks every character
against the Char production; bytes that are not in the encoding stop
it, and the error is placed where the text it decoded ends. A caller
may force an encoding known from elsewhere (`ForcedEncoding`, a
Content-Type's charset).

**DTDs.** The internal subset is always read: element types with their
content models, attribute lists (types, enumerations, defaults; the
first declaration of an attribute binds), general and parameter
entities, notations, comments and PIs. Parameter entity references are
expanded between declarations (and, in external text, inside them,
padded with spaces, and in entity values); the frames of the input stack
make that work across entity boundaries, and their serial numbers tell
whether a declaration, a group or a conditional section began and ended
in the same entity (a well-formedness error in the internal subset or
for a parameter entity between declarations, a validity error
otherwise). Defaults are added to start tags (`Specified` False in the
DOM), values of types other than CDATA collapsed, ID attributes marked
(`IsId`, `GetElementById`). An entity reference not declared is a
well-formedness error where XML says so (no DTD, standalone, or only an
internal subset without parameter entities) and a skipped entity
otherwise; an entity declared outside the document is one in a
standalone document.

**External parts** are never read by default. A resolver
(`Options.Resolver`, a method given the kind, public and system
identifiers and the base URI) allows them: the external subset (unless
`LoadExternalSubset` is False), external parameter entities and
external parsed entities (unless `LoadExternalEntities` is False). Their
bytes are decoded with their own encoding and their text declaration
checked and taken off (an XML 1.0 document refuses an entity of a later
version). An external parameter entity that is not read stops later
entity and attribute-list declarations from being processed (XML 5.1).
`TXmlFileResolver` resolves system identifiers as files, relative to
the base, optionally only below a root folder; nothing reads a network.

**Validation** (`Options.Validate`) checks every validity constraint of
XML 1.0: the root's type; elements declared, EMPTY ones empty, element
content matched against the content model (a Glushkov automaton whose
states are sets of positions, so models that are not deterministic match
too, child by child as the pull reader needs), mixed content's names;
attributes declared, of their type (ID unique, IDREF/IDREFS resolved at
the end, ENTITY/ENTITIES naming unparsed entities, NMTOKEN(S),
enumerations, NOTATION), #REQUIRED present, #FIXED kept; the
declarations' own constraints (one ID and one NOTATION attribute per
type, ID defaults, no duplicate tokens or mixed names, unique element
types and notations, notations declared, defaults of their type,
xml:space); the standalone document constraints; and with namespaces,
NCNames in ID, IDREF, ENTITY and NOTATION values. The first validity
error ends the parse unless `CollectValidityErrors` keeps them all
(`Diagnostics`), in which case a well-formedness error still ends it.

**Limits** (`Xml.Limits`, always on, adjustable per parse): elements
open at once (1024), name length (50 000 bytes), text, value, comment
and entity length (64 MiB), attributes per element (10 000), entities
nested (20), and entity expansion three ways: the total replacement text
produced (16 MiB), and its growth over the document read so far (10
times, once past 1 MiB), counted as each expansion begins, so a
"billion laughs" document is refused after a megabyte of expansion
(about 60 ms) and quadratic blowup in content or attribute values the
same way. Content models too big to match are refused, content model
groups and conditional sections nest at most 256 deep, an XPath
expression at most 1000, and the DTD is limited in size. The parser
keeps open elements and entities on stacks rather than recursing.

**The DOM** keeps children as linked lists. Nodes made by the document
or taken out of the tree belong to the caller until inserted; insertion
keeps the tree well-formed (nothing inside itself, a document has one
element and one document type and no text, nodes of another document
must be imported) and refuses the rest with xeUsage. Elements and
attributes have their qualified name, local name, prefix and namespace;
`LookupNamespaceUri` and `LookupPrefix` walk the declarations;
`CloneNode`, `ImportNode`, `GetElementsByTagName(NS)`, `TextContent`
and source lines and columns are there. The document numbers its nodes
in document order on demand (renewed after any change), which XPath
sorts by. The document type keeps the parsed DTD.

**Writing.** `TXmlWriter` writes to a stream or into a string, UTF-8
only. A start tag stays open until content or its end comes, so its
namespaces are worked out last: those the element and its attributes
are in are declared when not in scope, `xmlns=""` when an element in no
namespace is inside a default one, prefixes made up (`ns1` ...) for
namespaced attributes without one. Text and values are escaped (also
tabs and line breaks in values, which a parser would normalize), a
CDATA section with "]]>" is split. With `Indent`, elements go on lines
of their own except inside mixed content. Misuse is refused with
xeUsage: an attribute after content, a second root, text outside the
root, an end with nothing open, a late document type, bad names, "--" in
a comment, "?>" in a PI, characters XML does not allow or bytes that
are not UTF-8, anything after `EndDocument`. `Xml.Serializer` writes a
DOM tree through it, compact or indented, with the XML declaration and
the internal subset as read.

**Canonical XML** (`Xml.Canonical`): Canonical XML 1.0 and Exclusive XML
Canonicalization 1.0, with or without comments, of a document or of an
element's subtree (inclusive: the apex gets the namespaces and xml:
attributes in scope from its ancestors; exclusive: only the namespaces
used, plus an InclusiveNamespaces prefix list). Attributes are sorted by
namespace and local name, declarations by prefix, superfluous ones left
out, the xml namespace never declared, empty elements get end tags,
CDATA becomes text, and text and values are escaped as the
recommendations say. The examples of the C14N recommendation give
libxml2's output byte for byte.

**XPath 1.0** (`Xml.XPath.*`): the lexer with section 3.7's
disambiguation, a recursive descent parser to a syntax tree that
evaluates itself, all thirteen axes over the DOM (reverse axes count
predicate positions backwards; namespace nodes made by the evaluator on
demand and owned by it), node tests, predicates, the comparison rules
for node-sets, numbers and strings, the whole core function library
(counting characters, not bytes), numbers written and read as XPath
does, prefixes bound by the caller (`RegisterNamespace`), variables
(`SetVariable` and friends) and extra functions (`RegisterFunction`).
Results are node-sets in document order, strings, numbers or booleans;
`SelectNodes`, `SelectSingleNode` and `EvaluateString`/`Number`/
`Boolean` answer the usual questions. Floating point exceptions are
masked while an expression runs.

**xmltool** checks documents (`--noout`, `--valid`), prints them back
(`--format` indents), in canonical form (`--c14n`, `--exc-c14n`) or
queried (`--xpath EXPR`); an error is reported with its line and column
and exit status 1. A coretest line runs it on the system.

**Not done yet** (possible later additions): XML Schema, RelaxNG, XSLT,
XInclude, XML Base on the DOM, and an HTML parser (the browser has its
own, `Web.Html.*`); entity reference nodes in the DOM (references are
always expanded; one not read leaves nothing); XML 1.1; encodings beyond
the five above; the writer writes UTF-8 only; canonicalizing an
arbitrary XPath node-set (documents and subtrees are canonicalized);
Canonical XML 1.1.

**Tests.** `make xml-test` (part of `make test`) builds the units on the
host with range checks and runs `tools/XmlTest`: the reader (every node
type, attributes, defaults, namespaces, Skip, ReadSubtree, inner and
outer markup, ReadString), push parsing byte by byte and in chunks of 1
to 7 bytes giving the same events as parsing at once, SAX, documents
that are not well-formed refused with the right message, line and
column; encodings (UTF-8 with and without a mark, UTF-16 both ways with
and without, surrogate pairs, ISO-8859-1, US-ASCII, windows-1252, a
forced encoding, Shift_JIS and UCS-4 refused by name, bytes that are not
UTF-8 placed by line); DTD defaults and normalization, validation (each
kind of error, and errors collected), external parts read only through a
resolver; the limits (a billion laughs document refused in well under
2 seconds, quadratic blowup in content and attribute values, deep
nesting, long names and text, deep entities, many attributes); the DOM's
navigation, editing and refusals; the writer compact and indented
against exact output, its misuse refused, round trips through
serialization; Canonical XML of the recommendation's examples against
libxml2's output (`tools/XmlTest/c14n`, made by `xmllint --c14n` and
`--exc-c14n`), and subtrees; nearly 180 XPath expressions; and hostile
input: 9000 documents mutated at random (from a fixed seed) through the
DOM, the writer, both canonicalizations, XPath and the reader, which may
fail only with EXmlError and must give the same events in random chunks,
and 20 000 random XPath expressions. Then the
W3C XML conformance suite (xmlconf, downloaded into
`~/Downloads/sources/xmlconf`, `XMLCONF_DIRECTORY`; skipped when it is
not there): xmlconf.xml is read with libxml itself, external parts
through a file resolver kept inside the suite, and every XML 1.0 Fifth
Edition and Namespaces 1.0 test runs non-validating and validating (XML
1.1, earlier editions only and "error" tests left out); all 1974 pass in
both modes (valid 728, invalid 229, not-wf 1017). Failures are compared
with `tools/XmlTest/xmlconf-expectations.txt` (empty now; `make
xml-test-expectations` writes it), so a regression fails the run.
