# PDF

<!-- summary: libpdf (parsing, filters, encryption, fonts, images, rendering, text), the PDF Viewer -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## libpdf

**libpdf** (`userland/lib/pdf`, units `Pdf.*`, `libpdf.so`) reads PDF
documents (ISO 32000-1 and -2), draws their pages onto rasters and gives
their text with positions. It is written from the standard and its
companions (T.4/T.6 through libimage, T.88 for JBIG2, T.800 for JPEG
2000, the OpenType and Type 1/CFF specifications). It needs libfont
(outlines), libdrawing (the rasterizer, strokes, dashes), libimage (JPEG,
CCITT fax), libcompression (deflate) and libcryptography (MD5, SHA-2,
AES, RC4). Every unit builds on the host too (`make pdf-test`).

```
  Pdf.Renderer        pages to rasters: text, XObjects, images, shadings,
                      patterns, groups, soft masks, annotations
  Pdf.Interpreter     graphics state stack, paths, clipping, colours, gs
  Pdf.TextExtraction  Pdf.Navigation (outline, links, labels, properties)
=========== drawing ========================================================
  Pdf.PathPainting  Pdf.Raster (premultiplied pixels, blend modes, masks)
  Pdf.Images  Pdf.ImageSamples  Pdf.ImageDrawing  Pdf.ImageModel
  Pdf.Shadings (.Colors .Meshes .Triangles)   Pdf.ColorSpaces  Pdf.Functions
  Pdf.Fonts  Pdf.FontSubstitution  Pdf.CMaps (Pdf.CompactCMaps)  Pdf.Encodings
  Pdf.CffFonts  Pdf.Type1Fonts  Pdf.TrueTypeFonts  (Pdf.FontPrograms base)
  Pdf.Jpx.*  Pdf.Jbig2.*  Pdf.ArithmeticDecoder
=========== the file ======================================================
  Pdf.Document  Pdf.PageTree  Pdf.Security  Pdf.Filters
  Pdf.CrossReference  Pdf.Parser  Pdf.Lexer  Pdf.Objects
```

**Objects and parsing.** `TPdfObject` is one class for every kind
(null, boolean, number, string, name, array, dictionary, stream,
reference); containers own what is in them. The lexer is lenient where
writers are sloppy (numbers like `--5` or `.`, `#` escapes, nested
string parentheses) and bounded everywhere (strings at most 64 MB,
nesting 200 deep). An indirect object's stream length is checked against
the `endstream` that should follow and searched for when it is wrong.

**The cross-reference.** `TCrossReference` reads the last `startxref`,
classic tables and cross-reference streams (with hybrid `XRefStm`) and
follows `/Prev` through every incremental update (each section once). If
that fails, or an object is not where the table says, the whole file is
scanned for `N G obj` and object streams and the trailers merged
(`Rebuild`). Compressed objects come from object streams (cached).
Linearized files are read like any other.

**Filters.** `DecodeFilters` runs a stream's filter chain: Flate and
LZW with TIFF and PNG predictors, ASCIIHex, ASCII85, RunLength, CCITT fax
(libimage's decoder) and JBIG2 (with `JBIG2Globals`); DCT and JPX end
the chain and are decoded by the image code. Abbreviated names of inline
images are understood. Decoded data is limited to 512 MB a stream; a
broken stream gives what was decoded before the damage.

**Security.** `TPdfSecurityHandler` is the standard handler, revisions 2
to 6: RC4 40 to 128 bits, AES-128 and AES-256 (crypt filters, `Identity`,
`EncryptMetadata`), the owner and user passwords (R5's SHA-256 and R6's
hardened hash). `TPdfDocument.OpenFile` answers `OpenNeedsPassword` when
the empty user password does not open it; `Authenticate` tries a
password, or `OnPassword` asks for one while opening.

**Fonts.** `TPdfFont` reads a font dictionary: simple fonts through
their encoding (base encodings and `Differences`, the Adobe Glyph List,
TrueType's (3,1), (3,0) and (1,0) maps the way 9.6.6.4 says), Type 0
fonts through their CMap (embedded, Identity, or predefined ones from
`CMapDirectory`, `/lib/pdf/cmaps`, see below) and `CIDToGIDMap`, Type 3 fonts as content streams. The programs:
`TType1FontProgram` (PFA, PFB, eexec, flex, seac), `TCffFontProgram`
(Type1C and CIDFontType0C, using libfont's charstring interpreter) and
`TTrueTypeFontProgram` (glyf, OpenType CFF, collections; lenient about
missing or broken tables). A font without a program gets a substitute
(`Pdf.FontSubstitution`): the standard 14 and their usual aliases map to
the URW fonts with the same metrics (Nimbus Sans, Nimbus Roman, Nimbus
Mono PS, Standard Symbols PS, D050000L), others by name and descriptor
flags, CID fonts to Noto Sans CJK through the collection's Unicode map;
substitute glyphs are stretched to the widths the PDF gives. Text comes
from `ToUnicode`, then glyph names, then the collection's map.

**Predefined CMaps.** The system carries Adobe's predefined CMaps
(cmap-resources, BSD-3-Clause: the CJK encodings such as 90ms-RKSJ-H,
UniJIS-UTF16-V, UniGB-UCS2-H, B5pc-H, KSCms-UHC-H) in `/lib/pdf/cmaps`
as compact CMaps (`Pdf.CompactCMaps`), with `LICENSE` beside them.
`make pdf-cmaps` (`scripts/fetch-cmaps.py`) downloads them into
`~/Downloads/sources/cmap-resources`, never into the repository; without
it the build takes poppler-data's `/usr/share/poppler/cMap` when the
build machine has it, and otherwise leaves the folder out.
`tools/CMapCompile` reads each text CMap with libpdf's own parser and
writes what the parsed CMap holds: the codespace ranges, then the CID,
notdef and Unicode ranges in key order, each as the gap from the last
range, its span and its value less the one the previous range would
have given next (LEB128 varints, signed ones zigzagged), with runs of
single mappings folded into ranges; the whole deflated when that is
smaller. `usecmap` stays a reference by name (resolving it would add
about 1 MB: 74 of the CMaps use another), loaded the same way. Adobe's
7.1 MB of text become 1.07 MB in 195 files (poppler-data's 11.7 MB, 242
files: 1.44 MB). The loader tells a compact file from a text one by its
first bytes, loads each CMap when a document first uses it (about 1 ms
for UniJIS-UTF32-H, 5 ms parsing its text) and shares it; a compact
file that breaks any rule (keys that do not rise, a count or value past
the text parser's limits, bytes left over) is refused whole.

Text of CID fonts without `ToUnicode` comes from the collection's CID to
Unicode map (`CidToUnicodeMap`, Adobe-Japan1-UCS2 and so on: codes are
CIDs of 2 bytes, the "CID" they give the code point). cmap-resources has
no such CMaps, so the compiler makes them from each collection's
`cid2code.txt` (`CMapCompile.CidTables`): the main UTF-32 column, then
the other UTF-32 ones, then the UCS-2 ones (the half-width forms); of
several codes in a cell the first that is not a variant (no-break space,
spacing or combining accents, Kangxi radicals, compatibility
ideographs, vertical and compatibility forms, private use). That agrees
with poppler-data's maps for 97% (Adobe-Japan1) to 99.9% (Adobe-GB1) of
the CIDs both map; poppler-data also maps 6846 Adobe-Japan1 glyph
variants cid2code.txt gives no code for.

**Drawing.** Rasters are premultiplied `$AARRGGBB`. Paths are flattened
and stroked by libdrawing in user space (a skewed matrix skews the pen;
lines thinner than a pixel are drawn a pixel wide) and their coverage
anti-aliased with the non-zero or even-odd rule. All glyphs of a string
are one shape. Clips are masks of a byte a pixel, shared between saved
states. `Pdf.Raster.PaintSpan` composites through the clip, the soft
mask, the constant alpha and the blend mode (all sixteen, separable ones
in integers or floating point, non-separable by 11.3.5). Transparency
groups are drawn apart only when they need it (alpha below 1, a blend
mode, a soft mask) and composited; soft masks are made from their
group's luminosity (over the backdrop colour) or alpha, through the
transfer function. Tiling patterns are drawn once into a cell at device
resolution (content past the cell wraps) and repeated; shading patterns
and `sh` paint `Pdf.Shadings` (all seven types; meshes and patches as
Gouraud triangles). Colour spaces all become sRGB: CMYK as process inks
look (`CmykToRgb` interpolates between the sRGB colours of the eight ink
mixtures), CalGray, CalRGB and Lab through XYZ, ICCBased through its
alternate.

**Images.** `LoadImage` decodes 1 to 16 bits in any colour space with
`Decode`, colour-key and stencil masks, `SMask` (with `Matte`) and
`SMaskInData`; JPEG through libimage's `DecodeJpegSamples` (grey, RGB,
CMYK and YCCK as stored), JPEG 2000 through `Pdf.Jpx` and JBIG2 through
`Pdf.Jbig2`. Large images are decoded at no more than four times the
device area. `DrawImage` maps the unit square anti-aliased, nearest
when the image is drawn at its size, bilinear when enlarged, from a
mipmap when shrunk.

**JPEG 2000.** `Pdf.Jpx` decodes JP2 files and raw codestreams: tiles,
every progression order, precincts, code-block decoding with the MQ
coder (`Pdf.ArithmeticDecoder`, shared with JBIG2), both wavelets, the
component transforms, sub-sampled components and palettes.

**JBIG2.** `Pdf.Jbig2` decodes embedded streams and both file
organisations: generic regions (all templates, TPGDON, MMR), refinement,
symbol dictionaries and text regions (arithmetic and Huffman, refinement
and aggregation, custom tables), pattern dictionaries and halftones.
Extended templates and the colour extension are not done.

**Running a page.** `TPdfRenderer.RenderPage` runs the content stream
(and annotation appearances, fitted to their rectangles per 12.5.5,
except hidden and NoView ones) with the matrix from `PageMatrix`, which
maps the crop box at a scale and a rotation (the page's `/Rotate` plus
quarter turns). `RenderPageToRaster` does all of it onto a white raster.
Optional content in the default configuration's OFF list (and
membership dictionaries by their policy) is skipped. Running is bounded:
content nests 28 deep, q saves 256 states, a page runs at most 20
million operators, every exception in an operator is caught, and the
`Cancel` flag stops it from another thread.

**Text.** `ExtractPageText` runs a page without painting; each glyph
comes with its quad on the page. Glyphs are kept in content order; a
new line starts where the baseline changes or the text jumps back, a
space goes into gaps wider than a fifth of the text height. `Find`
searches the text (case folded for ASCII and Latin-1), `CharacterAt`
hit-tests.

**Navigation.** `Pdf.Navigation`: destinations (explicit, named in
`/Dests` or the name tree), the outline, link annotations (GoTo, URI,
Named actions), page labels (number trees, the five styles),
`FindPageByLabel`, and the document's properties (the Info dictionary,
the XMP title when Info has none).

**PDF writer.** `TPdfWriter` (`Pdf.Writer`) writes PDF 1.7 documents,
for the browser's printing and any program that saves one. Pages are
drawn one at a time on a `TPdfCanvas` (`Pdf.WriterCanvas`) of a size in
points (`PdfA4Width`, `PdfLetterWidth`, ...), top-down by default (the
origin at the top left, y downwards, as a layout's; the canvas puts the
flipping matrix first and places images and text upright) or PDF's own
bottom-up space. The canvas has paths (lines, cubic and quadratic
curves, rectangles; non-zero and even-odd fills, strokes with width,
caps, joins, miter limit and dashes; clips), `SaveState`/`RestoreState`,
`Transform`, colours as libdrawing's `$AARRGGBB` (alpha through shared
ExtGState objects, set only when it changes), `DrawImage`, `ShowGlyphs`
and `AddLink` (a URI link annotation). `ShowGlyphs` takes glyph ids
with their pen positions and the text each stands for (`TPdfGlyph`,
like the display list's placed glyphs) and writes them as one TJ array
per font, with the adjustments that put each glyph where it was given.
`AddImage` turns a surface into an image XObject (`Pdf.WriterImages`:
deflated RGB samples, a soft mask when any pixel is not opaque, the
same pixels written once however often they are added). `AddFont`
embeds a TrueType or OpenType file as a Type0 font with Identity-H
(`Pdf.WriterFonts`): TrueType outlines as a CIDFontType2 subset to the
glyphs shown (`Pdf.WriterFontFiles`: glyph ids kept, unused outlines
emptied, loca written again, only the tables a consumer reads, the
checksums new), CFF outlines as a CIDFontType0 with the whole file;
each with widths for the glyphs shown and a ToUnicode CMap, so the text
can be selected and searched. A CFF2 font, or a font with no file at
hand (a web font decoded in memory), goes through `AddOutlineFont`
(`Pdf.WriterOutlineFonts`): Type 3 fonts in parts of 256 glyphs whose
procedures are the outlines filled with the text's colour. The file
itself (`Pdf.WriterFile`) is numbered objects kept as text until saving,
streams deflated through libcompression, a cross-reference table and a
trailer with an ID; the Info dictionary has the title, author, subject,
keywords, creator, Producer FreePascalOS and the creation date.
`Pdf.WriterSyntax` writes numbers (four decimals, a point whatever the
locale), names, strings, text strings (UTF-16BE beyond ASCII) and
dates. Not yet: gradients and patterns, blend modes and soft-masked
groups, subsetting CFF, tagged (accessible) PDF, outlines (bookmarks)
and compressed object streams.

**Caches and threads.** A document may be used from several threads:
resolving objects is locked. `TPdfFontCache` keeps fonts per document
and is thread-safe; each renderer keeps its own images, shadings and
pattern cells for one page.

**Tests.** `make pdf-test` (tools/PdfTest) checks generated files
(`make-test-pdfs.py`, `make-image-pdfs.py`, `make-shading-pdfs.py`,
`make-jbig2-samples.py`, font fixtures): the parser and repair, every
filter, every revision of the security handler, Type 1, CFF and
TrueType programs against libfont, CMaps (and poppler-data's predefined
ones when `/usr/share/poppler/cMap` exists), compact CMaps (written
here, broken and mutated; and when there are predefined CMaps to
compile, every one compiled into `build/tools/pdf-test-cmaps` and
compared with its text: every code of 1 and 2 bytes, the ends of every
range and random longer codes, the splitting of strings; then
`cjk-predefined.pdf`'s Japanese, Chinese and Korean lines and PDF.js's
`mixedfonts.pdf` give their text, and the vertical line is drawn), JBIG2 (the T.88 Annex H
example), JPEG 2000, images and shadings against pdftoppm and
pdftocairo renderings, pixels probed on rendered pages, text extraction,
the writer (documents written and read back: no repair needed, page
sizes, the Info title, pixels of shapes, translucency, clips, an image
with alpha written once, text in a subset TrueType, a CFF and an outline
font extracted and drawn; left as `build/tools/pdf-writer-*.pdf`),
and fuzzing (mutated copies of every file opened, drawn and searched).
`PdfTest render FILE PAGE DPI OUT.ppm` draws a page;
`scripts/compare-pdf-rendering.py` scores pages against pdftoppm (the
mean channel difference and the share of visibly different pixels).
