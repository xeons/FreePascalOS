# Web engine: painting, resources and canvas

<!-- summary: Web.Paint display lists, rasterising, damage, the loader's resources, Web.Canvas -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). Styling, text and layout are in
[web-layout.md](web-layout.md).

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
reaches as far as the offset and blur do) and url(#id), an SVG filter
element of the same document (`Web.Paint.FilterReferences` builds its
graph when the list is built, with the border box as the bounding box;
the group reaches over the filter region whatever the content, and the
raster passes the box's origin in the group's surface; a reference to
no filter element turns the whole list off; see document-formats.md
for the filter engine). backdrop-filter (Filter Effects 2) is a `diBackdropFilter` item
before the background: the pixels below the border box so far (and a
blur's reach around it) are copied, filtered with the same functions
and put back within the box and its clips (rounded corners do not clip
it yet). Both properties interpolate in animations and transitions
(`Css.Interpolation`: the same functions in order, a shorter list
padded with identity functions; drop-shadow() and url() discrete).
The root's (or body's) background paints the canvas.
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

**Scroll events** (`Web.Layout.ScrollEvents`). Whatever moves a scroll
offset - the wheel, the keys, a scroll bar, a script, scrolling into
view - goes through `TDocumentLayout.SetScrollOffset`, which notes the
scroller (as CSSOM View's "pending scroll event targets"). The frame's
rendering steps (`QueueRenderingEvents`, with the animation events,
then each frame's) queue one task that fires `scroll` at the document
(bubbling to the window) for the viewport and at each element (not
bubbling) still in the document, once per frame however often it
moved. The web view asks for a frame while scroll events wait.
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
while the browser moves the port. Sticky boxes that can be drawn apart
become layers of their own (`Web.Paint.StickyLayers`, at most 8): a
sticky group at the top level of the list, holding no fixed or sticky
group, with a bounded ink extent that nothing drawn after it (outside
the fixed groups) reaches anywhere along its sweep (the ink stretched
to its limits). The port then leaves those groups out (`rlScrolled`
with `LeftOut`) and each layer is painted apart at offset 0 (`rlSticky`,
cut to the viewport's columns and the port's rows), and the view draws
them over the port at the offset of the moment (`StickyAxisOffset` in
`Web.Paint.StickyAxis`, shared with the browser). The content process
stacks the layers' pixels below the fixed layer in the shared surface
and sends their places and constraints (`TIpcStickyLayer` in the
frame info); the browser's `TRemoteFrames` works out each layer's
offset for the scroll it shows while it moves the port, so a sticky
header stays stuck as Firefox's compositor keeps it. Other sticky boxes
stay in the port and move with it until the renderer catches up.
`WebLayoutTest.BackingScroll` runs its fast scrolling with
a port too, checking the port against what scrolls painted whole, the
port with its sticky layer against the same, and the fixed layer
against the fixed boxes painted whole; `WebIpcTest.Frames` checks a
layer stuck, back in place and pushed out by its containing block.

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
start again (`PaintReuseGeneration`). A text box whose processed
text changes though its own text did not (a collapsible space after a
neighbour's text changed, a word start for text-transform) is stamped
too (`Web.Layout.InlineItems`): copied items would draw runs by offsets
into its old text. The painter builds again when the layout's tree
generation moved, not only its display list version (`Refresh`): an
attribute an image or control draws, or a text zoom, lays boxes out
again without moving the version, and a list kept then drew parts of a
line twice. The page's text index (`WebView.PageSelection`) is current
only for the same version and tree generation. On Amazon's product page 77% of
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
  saturate and sepia, on sRGB values; url() is not accepted yet (the
  attribute keeps its value; the SVG filter engine is not wired to
  canvases).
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
