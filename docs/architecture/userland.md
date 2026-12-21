# The userland, runtime library and images

<!-- summary: Userland programs and libraries, the runtime library, libimage -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## The userland

Everything in user mode is Free Pascal, compiled with `-Cg` (position
independent) against the Free Pascal runtime library:

- **The runtime library** (in libsystem.so) – System, ObjPas, SysUtils,
  Classes, Math, TypInfo, Types, StrUtils, DateUtils, Variants, fgl,
  Contnrs, SyncObjs and the rest of the generic RTL, from the compiler's
  sources, with the operating system parts in `rtl/fpc` (see "The runtime
  library" below).
- **si_prc** – the `_start` entry point linked into each program; it
  passes the program's unit tables and the initial stack to System.
- **libcryptography.so** – digests (`Crypto.Md5`, `Crypto.Sha1`,
  `Crypto.Sha256`, `Crypto.Sha512`, `Crypto.Blake2b` behind
  `Crypto.Digests`), `Crypto.Hmac`, `Crypto.Checksums`, `Crypto.Aes`
  (on the processor's AES instructions when it has them,
  `Crypto.AesInstructions`), `Crypto.ChaCha20` and `Crypto.Random`; for
  TLS also `Crypto.Poly1305`, `Crypto.ChaCha20Poly1305`, `Crypto.Ghash`,
  `Crypto.AesGcm`, `Crypto.Hkdf`, `Crypto.X25519`, and for checking
  signatures `Crypto.BigNumbers`, `Crypto.Rsa`, `Crypto.EllipticCurves`
  and `Crypto.Ecdsa`, for key exchange `Crypto.Ecdh` and ML-KEM-768
  (`Crypto.MlKem`, `Crypto.MlKemPolynomials`, `Crypto.MlKemRandom`, over
  `Crypto.Sha3`) (see "TLS and wget"). Every algorithm is checked
  against its published test vectors (`make crypto-test`).
- **libtls.so** – a TLS 1.3 and TLS 1.2 client with X.509 certificate
  checking (name constraints, OCSP stapling) and session resumption, the
  `Tls.*` units (see "TLS and wget"); it needs libcryptography and
  libsystem. wget uses it.
- **libquic.so** – a QUIC version 1 client with QPACK and HTTP/3, the
  `Quic.*`, `Qpack.*` and `Http3.*` units (see "libquic: QUIC and
  HTTP/3"), and libhttp's HTTP/3 connections; it needs libhttp, libtls
  (in its QUIC mode), libcompression, libcryptography and libsystem.
  h3get and wget use it.
- **libcompression.so** – deflate compression and decompression with the
  zlib and gzip wrappers, Adler-32 and CRC-32, streaming classes
  (`TInflater`, `TDeflater`), stream adapters and one-call functions on
  `TBytes`, the `Compression.*` units (see "Compression"); it needs only
  libsystem. libimage and gzip use it.
- **libpartitions.so** – partition tables (GPT and MBR) read, checked,
  changed and written on a disk or a disk image, the `Partitions.*`
  units (see "Partition tables"); it needs libcompression (CRC-32) and
  libsystem. The partition command uses it.
- **libsystem.so** – `Sys.Kernel` (one wrapper per system call),
  `Sys.Memory` (the runtime's heap: one heap per process), `Sys.Streams`
  (buffered standard input, output and error, with strings written and
  lines read as strings), `Sys.Text` (character classes), `Sys.Files`, `Sys.Processes` (PATH search, then the
  program folders, start, wait), `Sys.ProgramFolders` (executables under `/app`),
  `Sys.Environment`, `Sys.Time`, `Sys.TimeZones` (the IANA time zone
  database of `/usr/share/zoneinfo`, with `Sys.ZoneRules`,
  `Sys.ZoneTransitions` and the built-in `Sys.ZoneFallback`) and `Sys.LocalTime` (local times, the system's zone, setting
  it and the clock), `Sys.Libraries`, `Sys.Information`,
  `Sys.FileWatches` (watching files and folders: a watch, its changes
  read and handed out one by one), `Sys.FileCopies` (a file's contents
  copied in pieces with a progress routine that may stop it, no
  half-written file left behind, the side that failed told; links
  copied as links; permissions, times and, where allowed, owners kept),
  `Sys.Volumes` (the volumes with
  their labels, file systems, sizes, free space and mount points, and a
  watch on them coming and going), `Sys.Disks` (the disks and
  partitions, and a whole disk opened for reading and writing at byte
  offsets: see "Disks from user mode"),
  `Sys.Display` (the display devices: a framebuffer mapped, its size,
  format, DPI and modes), `Sys.Console` (terminal modes and size, on
  any terminal), `Sys.PseudoTerminals` (creating one, starting a
  program on it), `Sys.KernelOptions` (the kernel's command line),
  `Sys.ServiceControl` (talking to the service manager),
  `Sys.SystemSettings` (talking to the system settings service),
  `Sys.Keyboard` (the keyboards' layout and repeat, and the layouts),
  `Sys.Locks` (user-mode locks and atomic operations) and `Sys.Threads`
  (creating, waiting for and ending threads, through the runtime's thread
  manager). The heap is thread safe; buffered output is not synchronized.
- **libdrawing.so** – drawing in memory: `Drawing.Colors` ($AARRGGBB,
  blending in exact integer arithmetic), `Drawing.Rectangles`,
  `Drawing.Regions` (areas of rectangles that do not overlap: adding,
  subtracting and intersecting, for clipping and for what needs
  drawing again), `Drawing.Surfaces` (pixels of one's own or someone
  else's, such as a framebuffer), `Drawing.Canvas` (a surface, a clip
  region and an origin; fills, outlines, copies and blends of surfaces,
  stretched copies by nearest neighbour, gradients), `Drawing.Shapes`
  (Bresenham lines with both ends, ellipses and polygons filling the
  pixels whose centres are inside, dotted lines of any thickness whose
  dots lie on a checkerboard of the surface, so pieces drawn apart
  meet without a seam), round-ended anti-aliased strokes through any
  points (`Drawing.SmoothStrokes`: a brush's mark, one shape so
  overlaps blend once), quadratic and cubic Bezier curves as points
  (`Drawing.Curves`), anti-aliased rectangles with rounded corners
  (`Drawing.SmoothRoundedRectangles`; also with each corner's own
  elliptical radii, scaled down together as CSS says) and
  `Drawing.Bevels` (raised and sunken edges, the focus frame). Every
  shape is drawn as horizontal spans through one routine (`FillSpan`),
  which clips them and blends translucent colours. It needs only the
  runtime library.

  Anti-aliased drawing sits beside the exact shapes, which the crisp
  edges of the interface keep using. `Drawing.Rasterizer` covers each
  pixel by exactly the area of it a shape covers: a shape is edges with
  fractional ends (several outlines may make one; non-zero rule, so an
  outline the other way round cuts a hole); each edge adds the signed
  area to its right to the rows it crosses, summing along a row gives
  every pixel's coverage, and runs of equal coverage go through
  `FillSpan` with the colour faded by it; quadratic curves
  (`AddShapeQuadratic`, for glyph outlines) become enough edges to stay
  within a fiftieth of a pixel; under the even-odd rule a pixel's
  winding counts as far as it is from even (`ShapeCoverageBytes` gives
  the coverage of an area under either rule, for paints and masks).

  Vector graphics (SVG, and libweb's canvas) build on it:
  `Drawing.Transforms` (2 x 3 affine matrices: combining, inverting,
  the scale a transform gives lengths), `Drawing.Paths` (subpaths of
  lines, quadratic and cubic curves and elliptical arcs in SVG's
  endpoint form, which become cubic curves of at most a quarter turn;
  rectangles with elliptical corners and ellipses as SVG draws them;
  flattened through a transform into polylines that stray at most a
  tolerance from the curves, and bounds), `Drawing.Stroking` (the
  outline of a stroke as pieces that all turn the same way, so the
  non-zero rule fills their union and overlaps blend once: a rectangle
  per segment, a miter within the miter limit or else a bevel, a round
  join or a bevel at corners, butt, round or square caps, a dot or a
  square for a subpath of no length; worked in the space the width is
  given in and transformed after, so skews skew the stroke),
  `Drawing.Dashing` (dash patterns and offsets, an odd list used twice,
  every subpath starting the pattern again, closed ones dashed all the
  way round), `Drawing.Paints` (solid colours, linear gradients,
  two-circle radial gradients with a focal radius, patterns of a tile
  surface repeated or not, sampled at the nearest pixel or between
  four; gradients interpolate premultiplied through a 256 colour table
  and pad, reflect or repeat; everything sampled at pixel centres
  through the inverse of what placed it) and `Drawing.PaintFilling`
  (filling a shape with a paint under either rule at an opacity,
  through a coverage mask; masks multiply; a layer drawn over a canvas
  through a mask and an opacity, for group opacity, clip paths and
  masks). For canvas, `Drawing.Paints` also has conic gradients (an
  angle from a start, clockwise), patterns repeated along one axis only
  (`NoRepeatX`, `NoRepeatY`) and gradients mixed without premultiplying
  (`InterpolateUnpremultiplied`, as canvas gradients are);
  `Drawing.Compositing` composites colours by every Porter-Duff operator
  canvas names (source-over/in/out/atop, destination-over/in/out/atop,
  lighter, copy, xor) and the sixteen blend modes of Compositing and
  Blending Level 1 (separable ones per channel, hue, saturation, color
  and luminosity through SetLum/SetSat), in premultiplied floating point
  (an integer path for source-over), a span at a time with a weight per
  pixel (a clip's coverage) mixing the result with what was there;
  `Drawing.Blurring` approximates a Gaussian of standard deviation s by
  three box blurs of d = floor(s 3 sqrt(2 pi) / 4 + 0.5) (feGaussianBlur's
  rule, running sums, so the radius does not cost), on a byte plane or
  on colours premultiplied. `Drawing.CoverageBlending` blends a
  colour by a coverage gamma-correct (the light of both mixed, gamma
  1.8), a span of coverage bytes at a time: what text is drawn with.
  `Drawing.SmoothLines` draws
  lines one pixel wide or thinner by Wu's algorithm and wider ones as
  their outlines through the rasterizer (strokes and round joints add
  up into one shape, so overlaps are not blended twice);
  `Drawing.SmoothShapes` fills and outlines ellipses (outlines of enough
  straight edges to stay within a hundredth of a pixel of the curve) and
  polygons. `Drawing.Scaling` scales a surface smoothly: bilinear when
  growing, area averaging when shrinking (each direction on its own,
  whole number weights, colours weighted by alpha so transparent pixels
  lend no colour), the same size an exact copy.
- **libfont.so** – text: `Font.Faces` (a face: a line height, the
  baseline and underline, and glyphs with their own advances, bearings
  and bitmaps, as bits or as 8-bit coverage, or rendered from an
  outline font; kerning pairs; a monospaced face is one whose advances
  are equal), `Font.Psf` (PSF1 and PSF2 bitmap fonts with their Unicode
  tables), `Font.Coverage` (coverage fonts: anti-aliased bitmaps
  rendered beforehand, one pixel size a file), the TrueType units
  (below), `Font.Utf8` (decoding, one U+FFFD for every bad sequence),
  `Font.Text` (font sets of one family; a face picked by point size and
  DPI: a bitmap face of exactly that pixel size, else the outline font
  made into a face at that size, else the largest bitmap face not larger
  than asked; measuring and drawing with advances and kerning) and
  `Font.Files` (families, one directory each in `/lib/fonts` with their
  licences: `terminus`, Terminus in heights 12 to 32, regular and bold,
  the console's and the terminal's font, monospaced, a face standing for
  an em six sevenths of its height, so faces of both kinds picked for
  one size match; `dejavu-sans` and `dejavu-sans-mono`, DejaVu Sans and
  DejaVu Sans Mono 2.37, TrueType, regular and bold (with obliques in
  the full set); the other outline fonts, see "Fonts" below; all of them
  kept in `userland/data/fonts` and put in by the build). Listing a family reads
  only the start of each file, its size and weight (for a TrueType font
  its table directory, head and OS/2); a face's glyphs are read the
  first time it is picked, so a program does not load every size. Sizes
  are in points, so text is the same size on any display.

  Fonts. The outline fonts are all freely licensed and kept in the
  repository, in `userland/data/fonts/<family>/`, each family with its
  `LICENSE` (where the fonts come from, their copyright and licence as
  they state them, the licence's full text) and a `SOURCE` line
  (upstream, version, the Arch Linux package they were taken from);
  `userland/data/fonts/MANIFEST` lists them all (family, directory, files,
  licence, version, package). Licences: SIL OFL 1.1 (Liberation, Noto
  with CJK and colour emoji, Source Sans 3, Cantarell, Roboto, Open
  Sans, Inconsolata), Bitstream Vera with DejaVu's public-domain
  changes, MIT and Bitstream Vera (Hack), AGPL 3.0 with URW's font
  exception (the URW base 35), Apache 2.0 (Droid Sans Fallback); about
  85 MB, the Noto CJK collections and Noto Color Emoji the largest
  (`.gitattributes` marks font files binary). `scripts/fonts.list`
  names each family, its files, sets, package, upstream and licence.
  The build takes the fonts from the repository only, never from the
  build machine: `scripts/install-fonts.py` puts the set `FONT_SET`
  names into /lib/fonts (a section's `sets`, and its `core-files` or
  `base-files` when the set takes only some of its files), with each
  family's LICENSE and SOURCE and the set's rows of the MANIFEST.
  `make update-fonts` (`scripts/update-fonts.py`, run by hand) refreshes
  `userland/data/fonts` from the build machine's packages, taking a family
  only when all its files are there, its licence file says what the
  list expects and every font's own name table (copyright, licence
  description) agrees; anything else is skipped with a message and
  the repository's copy kept.
  `FONT_SET=full` (amd64's default, about 80 MB: DejaVu Sans and Sans
  Mono; Liberation Sans, Serif and Mono, metric-compatible with Arial,
  Times New Roman and Courier New; DejaVu's obliques and Serif; Noto Sans, Serif and Mono;
  Noto Sans for 34 scripts with Symbols, Symbols 2 and Math; Noto Color
  Emoji; Noto Sans CJK regular and bold; Source Sans 3; Cantarell;
  Roboto; Open Sans; Hack; Inconsolata; the URW base 35: Nimbus Sans,
  Sans Narrow, Roman and Mono PS, P052, C059, URW Bookman, URW Gothic,
  Z003, Standard Symbols PS, D050000L), `core` (arm64's default, 6.7 MB,
  1.4 MB of it Droid Sans Fallback for CJK: DejaVu Sans and Sans Mono
  and Liberation regular and bold, Noto Sans Symbols 2; the system
  image is the Raspberry Pi's RAM disk, served xz-compressed over TFTP)
  or `base` (DejaVu Sans and Sans Mono regular and bold: what the host
  tests lay pages out with, in build/tools/base-fonts, so their expected
  layouts do not change when fonts are added; the web layout test's
  system font matching uses all of `userland/data/fonts`, and the font
  test's CFF, collection, variable and emoji fixtures are made from the
  repository's files). The system disk
  grows with its contents (at least 64 MiB; 160 MiB with the full set).
  The interface keeps DejaVu Sans; a family a program lists (the font
  dialog) may be any of them. A family's italic faces are left out of
  its font set (the interface draws upright text).

  `Font.Configuration` reads `/etc/fonts.conf` (userland/data/etc): in
  `[families]`, a generic family or font name and the families that
  stand for it (the first installed taken); in `[fallback]`, the
  default chain; in `[scripts]`, a script's code point ranges and the
  families tried first for them (CJK, Arabic, Hebrew, the Indic
  scripts, Thai, ..., emoji, symbols, math). Without the file, built-in
  settings give DejaVu Sans and DejaVu Sans Mono. Font.Text measures
  and draws a character a face lacks with `FallbackFaceFinder`'s face
  (Font.Files sets it: the configured chain's families, each listed
  and read when first reached, a face of the same pixel size and
  weight, the answers remembered), on the same baseline, without
  kerning to its neighbours; zero-width joiners and variation selectors
  take no room.

  TrueType: `Font.FontData` reads big-endian numbers inside a table,
  every read checked against the table's end in 64-bit arithmetic.
  `Font.TrueType` (`LoadTrueTypeFont`) opens a font: the table
  directory (every table inside the file; a collection's face by its
  index, `FontFaceCount`), `head` (units to the em, 16 to 16384; the
  loca format; the weight bit), `maxp`, `hhea` and `hmtx` (advances;
  glyphs past the last advance share it), `OS/2` (weight class; the
  line if hhea has none), `post` (underline), the outlines (`loca` and
  `glyf`, in order; else `CFF ` or `CFF2`; else colour bitmaps alone)
  and `cmap`; anything wrong refuses the font. A variable font is its
  default instance (glyf and CFF2 hold it; blends keep their defaults).
  `Font.CffData` reads CFF INDEXes (16- or 32-bit counts) and DICTs,
  `Font.CffOutlines` the CFF table (Top DICT, CharStrings, Private DICT
  and local subroutines; CID-keyed fonts' FDArray and FDSelect formats
  0 and 3, as Noto CJK has) and CFF2's (FDSelect format 4, the variation
  store's region counts), and `Font.CffCharStrings` runs Type 2
  charstrings into cubic outlines (moves, lines, the curve operators
  and flex family, subroutines with their bias, hints skipped, widths
  dropped, arithmetic, CFF2's blend and vsindex; ten levels of calls,
  200000 operators, points within a million units, or the glyph is
  refused). Cubic control points are marked in the outline
  (`TOutlinePoint.Cubic`); rendering cuts cubics with libdrawing's
  `FlattenCubicCurve`. `Font.ColorBitmaps` reads CBLC strikes and index
  subtables (formats 1 to 5) and CBDT images (formats 17 to 19, PNG),
  decoded through `ColorBitmapDecoder` (set by the toolkit and libweb to
  libimage's) and scaled smoothly from the nearest strike to the size;
  a colour glyph is a bitmap of colours (`TGlyphBitmap.Colors`) cached
  like coverage. `Font.CharacterMaps` also takes a symbol font's map
  (3/0, its U+F020 to U+F0FF also at U+0020) and looks variation
  sequences up in format 14.
  `Font.CharacterMaps` reads the Unicode subtable, format 12 (3/10,
  0/4, 0/6) before format 4 (3/1, 0/0-3), into mappings by code point.
  `Font.GlyphData` reads outlines: simple glyphs (flags with repeats,
  delta coordinates) and composite ones (offsets or matched points,
  scale, x and y scale or 2x2 matrix, nested to a depth of 8); a broken
  glyph is refused and drawn as nothing. `Font.Kerning` takes GPOS pair
  kerning (lookup types 2 and 9, formats 1 and 2, from the kern
  features of the Latin script's default language system, else the
  default script's) when the font has it and the `kern` table (format
  0, horizontal) otherwise, read in place. `Font.Outlines` is the model
  the rest uses (`TOutlineFont`: metrics in font units, mappings,
  advances, outlines, kerning).

  Rendering (`Font.GlyphRendering`): the outline scaled to the pixel
  size (the em), hinted, and its lines and quadratic curves (on-curve
  points implied between two off-curve ones) handed to libdrawing's
  rasterizer: exact area coverage, non-zero winding, curves cut into
  lines no more than a fiftieth of a pixel off. The pen may sit a
  quarter, half or three quarters of a pixel along (subpixel
  positioning). Hinting (`Font.Hinting`) is a light autohinter of the
  system's own, vertical only, chosen over running the fonts' TrueType
  bytecode: from the letters themselves it measures the font's blue
  zones (baseline, x height, cap height, ascender, descender, with the
  round letters' overshoot), and in each glyph finds level edges, puts
  those in a zone on its height rounded to whole pixels (the overshoot
  only once it comes to half a pixel), makes a bottom edge and the top
  edge over it into a stem of whole pixels (at least one), and moves
  every other point by the piecewise-linear map those edges make.
  Nothing moves sideways, so advances and shapes stay as designed and
  hinted text measures as unhinted text does. `Font.GlyphCache` keeps
  rendered glyphs by font, pixel size, glyph, subpixel offset and
  hinting, at most 2048 glyphs and 2 MB of coverage, the least recently
  used pushed out first (a hash table and a list of use through one
  array). `Font.OutlineFaces` makes a face of a size: ascender and
  descender rounded up (as FreeType gives them) plus the line gap, the
  underline just under the baseline, advances and kerning rounded to
  whole pixels (the interface's metrics are as they were with the
  pre-rendered fonts). `MeasureText` and `DrawText` keep the pen on
  whole pixels, as layout measures; `MeasureTextPrecisely` and
  `DrawTextPrecisely` use the exact advances and quarter-pixel pens.
  Coverage is blended in the text colour gamma-correct
  (`Drawing.CoverageBlending`: the light of both colours mixed, gamma
  1.8; over a pixel that is not opaque, the usual blend).

  Both libraries build on the host too, without `Font.Files`: `make
  drawing-test` (part of `make test`) runs `tools/DrawingTest`, which
  checks colour arithmetic, regions, clipped fills, the exact pixels of
  lines, ellipses and polygons, copies, gradients, bevels, malformed
  UTF-8, a PSF1 font built by the test, and Terminus glyphs drawn pixel
  for pixel against their bitmaps; the rasterizer's exact coverage on
  squares, half pixels and diagonals, holes and joins, cutting at the
  surface's side; smooth lines (whole rows, half rows, a whole pixel a
  column, the same from either end, symmetric diagonals, wide lines),
  ellipses and rings (symmetric, adding up to their areas), polygons
  and smooth scaling (exact values for growing, shrinking, thin lines
  and transparency); a coverage font built by the test (measured with
  kerning, drawn pixel for pixel gamma-correct, every truncation and
  broken table refused), DejaVu Sans (metrics, kerning, glyphs drawn
  exactly as rendered, ASCII within the line) and a family read only
  when picked, in every size; and writes a sample picture
  (`build/tools/drawing-sample.ppm`). `make font-test` (part of `make
  test`) runs `tools/FontTest` (with range checks) on fixtures
  `tools/FontTest/make-font-fixtures.py` makes: fonts put together byte
  by byte (simple, curved and composite glyphs, both loca formats, both
  character map formats, a kern table, GPOS formats 1 and 2 through an
  extension), broken copies that must be refused (and every truncation),
  broken glyphs refused, and what FreeType (freetype-py, else the
  FreeType library through ctypes) and HarfBuzz (Pillow's Raqm layout)
  make of them and of DejaVu Sans, Bold and Mono: character map lookups,
  advances, kern table pairs and GPOS kerning exactly, line metrics,
  and glyphs rendered unhinted at four sizes and four subpixel offsets
  compared pixel by pixel with FreeType's (within 24 a pixel and 1.5 on
  average); the hinter (E's and H's bars, baseline, x height and cap
  height on whole pixels, no overshoot at small sizes), the text API,
  gamma-correct blending, subpixel glyphs, the cache's limits and order
  of use, and font sets giving every size with faces that never move;
  with the build machine's fonts when it has them (the fixtures name
  them, else the checks are skipped saying so): Source Sans 3, Nimbus
  Sans, Cantarell (CFF2) and Noto Sans CJK's first and third faces
  rendered against FreeType (cubic curves within 48 a pixel and 7.5 on
  average: FreeType cuts them more coarsely), a collection's faces
  mapping one character to their own glyphs, Noto Color Emoji drawn in
  colour through libimage, DejaVu Sans made into WOFF2 by woff2_compress
  unwrapped glyph for glyph as the original (every truncation refused),
  randomly damaged CFF data never raising, Liberation Sans with Arial's
  advances, and userland/data/etc/fonts.conf read.
  On the system, `drawtest` draws a window on the display in DejaVu
  Sans, everything sized by the display's scale and DPI; the input test
  checks it in a screen dump.
- **libimage.so** – images and image files (see "Images" below): the
  model (`Image.Model`, `Image.Metadata`, `Image.Frames`), handing
  pixels to libdrawing (`Image.Surfaces`), playing animations
  (`Image.Compositing`), `Image.Orientation`, `Image.Scaling`, `Image.Resampling`,
  parts of images copied, put, blended, filled and flattened
  (`Image.Areas`), flood fill with a tolerance (`Image.FloodFill`, a
  scanline fill with a mask), turning, mirroring, inverting and skewing
  (`Image.Transforms`),
  colour management (`Image.ColorProfiles.*`), the
  codec registry (`Image.Codecs`, `Image.StandardCodecs`), scalable
  images (`Image.Scalable`: a TImage whose pixels are a rendering at
  its natural size and which draws itself again at any other size,
  keeping the last few renderings; SVG's, from libsvg) and loading
  and saving (`Image.Files`); BMP and DIB (`Image.Bmp.*`), ICO and CUR
  (`Image.Ico.*`), GIF (`Image.Gif.*`), JPEG (`Image.Jpeg.*`), PNG,
  TIFF and JPEG XL (`Image.Jxl.*`, decoding only). It
  needs libdrawing and libsystem; `imageinfo` uses it. It builds on the
  host too: `make image-test` (part of `make test`). SVG files are read
  by libsvg's codec, which joins the registry in any program that uses
  libsvg (see "SVG (libsvg)").
- **libsvg.so** – SVG documents, their rendering and SVG as an image
  (see "SVG (libsvg)"); it needs libcss, libfont, libimage and
  libdrawing. libweb uses it; `make svg-test` checks it on the host.
- **libjson.so** – JSON reading and writing for any program (see "JSON
  (libjson)"): the strict parser and its options, the document model,
  the pull reader, the push parser, the streaming writer, JSON Pointer,
  Patch and Merge Patch, RTTI mapping. It needs only libsystem;
  `jsonformat` uses it; `make json-test` checks it on the host.
- **libxml.so** – XML for any program (see "XML (libxml)"): a pull
  reader, SAX and a DOM over one conforming parser (push parsing,
  encodings, DTDs and validation, limits against hostile documents), a
  streaming writer, Canonical XML and XPath 1.0. It needs only
  libsystem; `xmltool` uses it, `make xml-test` checks it on the host
  (with the W3C conformance suite).
- **liblogging.so** – the system's log for its readers and its service
  (see "Logging"): the journals' format, segments and channels with
  rotation and retention (`Logging.JournalFormat`,
  `Logging.JournalSegment`, `Logging.Journal`), filters
  (`Logging.Filters`), export as text, JSON and CSV (`Logging.Export`),
  times as people write them (`Logging.TimeRanges`) and the log
  service's client (`Logging.Client`). It needs libcryptography (CRC-32C)
  and libjson; writing records is libsystem's (`Sys.Logging`). All but
  the client and the times build on the host: `make logging-test`.
- **libconfiguration.so** – settings, the user's over the system's (see
  "Settings" below): `Configuration.Names`, `Configuration.Values`,
  `Configuration.Documents`, `Configuration.Storage`,
  `Configuration.Scopes`, `Configuration.Settings`,
  `Configuration.FileStorage` and `Configuration.Locations`. It needs
  only libsystem; libwindowing uses it (`Windowing.MouseSettings`, `Windowing.KeyboardSettings`). All
  but the last two build on the host too: `make settings-test` (part of
  `make test`) runs `tools/SettingsTest` over a storage in memory.
- **libtlstest.so** – a small library in assembly with TLS and
  initializer arrays, which Free Pascal does not emit; `threadtest` uses
  it to test the loader and the runtime.
- **libcoreutils.so** – `Util.CommandLine` (`TCommandLine`: GNU style
  options, grouped short options, long options with abbreviations,
  `--help` and `--version`), `Util.Numbers` (numbers in arguments),
  `Util.Messages` ("program: message: error" diagnostics), `Util.Input`,
  `Util.Paths`, `Util.Sorting` (stable merge sort), `Util.Sizes`,
  `Util.Directories`, `Util.FileTree` (copying, on `Sys.FileCopies`, removing and walking
  trees), `Util.RegularExpressions` (POSIX BRE and ERE with groups),
  `Util.Modes` (chmod modes), `Util.Dates`, `Util.BaseEncoding`,
  `Util.DigestTool`, `Util.Accounts` (/etc/passwd and /etc/group, read
  again when they change), `Util.AccountFiles` (writing the account
  files safely, under their lock), `Util.AccountChanges` (adding,
  removing and changing accounts), `Util.SystemRequests` (asking the
  system settings service from a tool), `Util.KernelOptionText` (a
  kernel options file's words read and edited in place) and
  `Util.BootOptions` (the boot volume, found as the hardware report
  finds it, and its options file of the next boots),
  `Util.Logins` (logging a user in: the account, the password, starting
  a program as the user), `Util.LineEditor` (the shell's line editing
  and history, with `Util.LineEditing` and `Util.LineCompletion`) and
  `Util.Commands` (running a command, signal names). They all work on
  strings; passwords alone stay in heap blocks the caller wipes
  (`ReadPassword`, `ForgetPassword`).
- **sh** – lexer, parser to a syntax tree, word expansion and execution;
  on a terminal (the console or a pseudo-terminal) it reads lines through `Util.LineEditor` (cursor keys,
  history in `$HOME/.sh_history`, Tab completion; a line longer than the
  screen scrolls sideways, so redrawing needs only carriage return,
  backspace and spaces and works on serial terminals too).
  The syntax tree has a class per kind of command (`Shell.Nodes`);
  simple commands run through `Shell.Commands`, pipelines through
  `Shell.Pipelines`, redirections and here-documents through
  `Shell.Redirections`.
  Pipelines start their external programs first and then run builtins and
  compound commands inside the shell, so no stage waits for one that has
  not started. The language has `case`, functions (`Shell.Functions`: a
  copy of the body and its source text, so command substitutions, which
  run as a new `sh`, are given the functions and variables first) with
  per-call positional parameters, `local` and `return`, here-documents
  (collected by the lexer; fed through a pipe, or a file in `/tmp` when
  larger than a pipe holds) and redirections on compound commands. The
  builtins about running commands (`eval`, `exec`, `command`, `type`,
  `return`, `local`) are in `Shell.CommandBuiltins`; job control (see
  "Job control") in `Shell.Jobs` and `Shell.JobBuiltins`. A `${...}`
  expansion is one word to the lexer whatever blanks and quotes it holds
  (`${prefix:+-C "$prefix"}`), and `. NAME` without a slash looks for
  NAME in PATH's folders, then the current one (git's scripts source
  `git-sh-setup` from its exec path so). A list item ending in `&` that
  is programs alone starts them as a background job; anything that would
  run inside the shell - a compound command (`( ... ) &`, `{ ...; } &`,
  a loop), an and-or list, a builtin or a function - runs, as in a POSIX
  subshell, in a new `sh` given the variables, positional parameters and
  functions first and the item's source text (kept by the parser,
  `TSequenceNode.BackgroundTexts`), and that shell is the job (`$!`,
  `jobs`, `wait`, `kill %N`), so the next command starts at once and the
  item cannot change the shell (its `cd` or assignments stay its own).
  An item holding a here-document (whose body is not in its text) still
  runs inside the shell. A foreground `( ... )` runs inside the shell, as
  `{ ...; }` does. Scripts with a `#!` line run
  through their interpreter (the kernel's, see "Scripts as programs").
- **coreutils** – one program per file in `userland/commands/coreutils`.

Units may have initialization and finalization sections and threadvars
(see "Thread-local storage and initialization"); the libraries themselves
have no initialization code of their own, except Free Pascal libraries
built for `LoadLibrary` with `si_dll`.

## The runtime library

User programs get the real Free Pascal runtime library: reference
counted strings, dynamic arrays, exceptions, classes and interfaces,
variants, generics, text and typed files, threads, SysUtils, Classes and
the rest. The generic code comes from the compiler's source tree
(`FPC_SOURCE`, `/usr/lib/fpc/src` by default: `rtl/inc`, `rtl/x86_64`,
`rtl/objpas`, `packages/rtl-objpas`, `packages/rtl-unicode` and
`packages/fcl-base`); `rtl/fpc` holds what depends on this kernel:

- `system.pp` and its include files: `sysos.inc` (the system call and the
  mapping of Abi errors to `InOutRes`), `sysheap.inc` (memory for the heap
  manager), `sysfile.inc` and `sysdir.inc` (files and directories, for
  `Assign`/`Reset`/`Rewrite`, `BlockRead`, `MkDir` and so on),
  `systhrd.inc` (the thread manager: kernel threads, threadvars,
  recursive critical sections and events on the wait-on-address call) and
  `sysdl.inc` (`LoadLibrary`/`GetProcAddress` on the kernel's loader,
  running the new libraries' initializers), `sysdyntls.inc` (dynamic
  thread-local storage of libraries loaded at run time) and
  `syslibraries.inc` (Free Pascal libraries loaded at run time).
- `si_prc.pas` – program startup; `si_dll.pas` – the startup of Free
  Pascal libraries loaded at run time.
- `sysutils.pp` – files, directories, `FindFirst`, file dates, disks,
  time, environment, `ExecuteProcess` and error messages on the system
  calls; the Unicode string manager (`fpwidestring`) is installed with
  it, so `AnsiUpperCase`, `AnsiLowerCase` and friends map the case of
  every character.
- `unicodecasemapping.pp` – mends fpwidestring's UTF-8 case mapping,
  which in release 3.2.2 returned the result with a #0 after it (and so
  made `AnsiStrUpper` and `AnsiStrLower` fail with a range error);
  malformed UTF-8 keeps its bytes.
- `exactstringcompare.pp` – the manager's comparisons, exact as Free
  Pascal's on Linux without cwstring: case-sensitive ones (`CompareStr`,
  `AnsiCompareStr`, `AnsiStrComp`, `AnsiStrLComp`) compare the bytes,
  which is code point order for UTF-8; case-insensitive ones
  (`AnsiCompareText`, `AnsiStrIComp`, `AnsiStrLIComp`, and so
  `TStringList` lookups, sorting and duplicate checks) the bytes after
  the simple Unicode upper-casing (`'é'` is `'É'`; `'ß'` stays `'ß'`, so
  `'straße'` is not `'STRASSE'`); UnicodeString and WideString ones the
  UTF-16 code units, with `coIgnoreCase` after upper-casing. Nothing is
  collated: spaces and punctuation always count (with the root Unicode
  collation, which SysUtils used to install, `'X-Foo'` and `'XFoo'`
  compared equal and Indy misread HTTP request lines). `UnicodeDucet`
  is no longer built into libsystem; a program that wants collation
  compiles it from the FPC sources and calls `unicodedata` itself.
- `classes.pp` and `tthread.inc` – Classes with the portable TThread.
- `dynlibs.inc` – FreePascalOS's part of FPC's generic `dynlibs` unit
  (`rtl/inc/dynlibs.pas`, built from the FPC sources): `TLibHandle`,
  `NilHandle`, `SharedSuffix` (`so`), `LoadLibrary`, `SafeLoadLibrary`,
  `GetProcedureAddress`, `GetProcAddress`, `UnloadLibrary`,
  `FreeLibrary` and `GetLoadErrorStr` go through the manager System
  installs (`sysdl.inc`); `GetLoadErrorStr` says what failed as dlerror
  does (`libfoo.so: No such file or directory`).
- `dos.pp` – the Turbo Pascal compatible Dos unit: FPC's declarations
  and portable part (`rtl/inc/dosh.inc`, `dos.inc`) with the rest on
  SysUtils: `FindFirst`/`FindNext`/`FindClose` with `SearchRec`,
  `GetFAttr`/`SetFAttr`, `GetFTime`/`SetFTime`, `FExpand`, `FSearch`,
  `DiskFree`/`DiskSize` (drive 0 the current directory's volume, any
  other the system volume), `GetEnv`/`EnvCount`/`EnvStr`,
  `GetDate`/`GetTime` (UTC), `DosVersion` (the kernel's release), `Exec`
  with `DosExitCode`, and `DosError` with the DOS codes; `SetDate` and
  `SetTime` change nothing.
- `masks.pp` – `Masks` with the interface of Lazarus' LazUtils unit
  (written here, not copied): `TMask`, `TMaskList`, `MatchesMask`,
  `MatchesMaskList`, `MatchesWindowsMask`, `MatchesWindowsMaskList`;
  `*`, `?`, `[set]`, `[a-z]`, `[!set]` and `[^set]` over UTF-8
  characters, case-insensitive unless asked, `EMaskError` for a set
  without its `]`.

The extra units are compiled into libsystem with the rest
(`rtl/fpc/buildrtl.pp`) and their units go to
`/usr/lib/fpc/3.2.2/units/<cpu>-freepascalos/rtl`, so programs compiled
for the target, inside the system or by the cross compiler, find them
like SysUtils.

Units Free Pascal has on Unix that terminal programs use are in
libsystem with the same interface where the system can give it:

- `termio` (`userland/lib/system/termio.pas`): `Termios`/`TTermios`
  with the Linux flag values, `TCGetAttr`, `TCSetAttr` (`TCSANOW`,
  `TCSADRAIN`, `TCSAFLUSH`), `CFMakeRaw`, `CFSetISpeed` and friends,
  `TCFlush`, `TCDrain`, `TCFlow`, `TCSendBreak`, `TCGetPGrp`/`TCSetPGrp`,
  `IsATTY` (a handle or a `Text`) and `TTYName`. `ECHO`, `ICANON` and
  `ISIG` are the console modes, `ICRNL` is `ConsoleModeKeepReturn`
  (cleared), `VMIN` and `VTIME` the read limits (tenths of a second as
  milliseconds; see "Pseudo-terminals"); the other flags are kept and
  given back but change nothing (output always goes to the next line on
  a line feed, input is 8-bit). The window size, which Unix programs
  read with `fpIOCtl(TIOCGWINSZ)`, is `TCGetWinSize` and `TCSetWinSize`
  (POSIX's `tcgetwinsize`) with a `TWinSize` record. Handles are the
  system's (0, 1, 2 the standard ones, as on Unix); there is no errno,
  so a call that returns -1 leaves its error in `TermioLastError`. A
  raw-mode program:

  ```pascal
  TCGetAttr(0, Saved);
  Raw := Saved;
  CFMakeRaw(Raw);
  Raw.c_cc[VMIN] := 1;
  Raw.c_cc[VTIME] := 1;          { 0.1 s between the bytes of a key }
  TCSetAttr(0, TCSAFLUSH, Raw);
  ...                            { read keys from handle 0 }
  TCSetAttr(0, TCSANOW, Saved);
  ```

  A full-screen program hears a new window size through
  `Sys.TerminalResizes` and requests to end through `Sys.Termination`
  (see "Notifications and requests to end"). `termiotest` (run by
  coretest) drives a copy of itself on a pseudo-terminal: `IsATTY` and
  `TTYName`, the first settings, raw mode, a key read without Enter,
  Enter as a carriage return, reads that never wait and that wait 0.3 s,
  an escape sequence read whole and a lone Escape told from it, typed
  input flushed, the default read limits back after setting the mode,
  the window size and a new one, and the settings given back.

System lives in libsystem.so, shared by the program and all its
libraries, but the compiler puts the unit tables (`INITFINAL`, the
threadvar and resource string tables) into the program. As for Free
Pascal's Windows DLLs, System is built with
`FPC_HAS_INDIRECT_ENTRY_INFORMATION`: `si_prc` collects the tables and the
initial stack into a `TEntryInformation` and calls `SysEntry`. Text is
UTF-8 everywhere (`DefaultSystemCodePage`, file names, the console).
Standard output is written line by line on the console and in buffers
otherwise; error output (`StdErr`, `ErrOutput`) line by line wherever it
goes, so a program that hangs or crashes does not lose its diagnostics
(coretest checks the order through a pipe). Times are UTC in the
runtime (SysUtils' `Now`); programs show local times through
`Sys.LocalTime` (see "Time zones"). The runtime is checked by `rtltest` (strings, arrays,
exceptions, classes, generics, files, searching, threads, processes),
the units for programs from other systems by `rtlcompattest` (exact
comparisons, dynlibs, dos, masks), and the case mapping, comparisons
and masks also on the host by `make runtime-text-test`
(`tools/RuntimeTextTest`, over the host's fpwidestring).

## Images

libimage (`userland/lib/image`) holds one model for every image format
and a decoder and an encoder per format, picked by the content's
signature, never by the file's name.

**The model.** A `TImage` is Width x Height pixels in libdrawing's
colours: a LongWord `$AARRGGBB` each, straight (not premultiplied)
alpha, so blue, green, red, alpha in memory, lines one after the other
with no gap. That is a libdrawing surface already: `ImageSurface` gives
a surface on the image's pixels without copying anything (to draw it,
or draw on it), `SurfaceTakingImage` and `ImageTakingSurface` move the
pixels from one to the other without a copy (a surface with a stride of
its own is copied). Beside the pixels an image has its resolution (dots
per inch, 0 when unknown), the orientation it is meant to be seen in
(EXIF's eight; the pixels stay as stored and `OrientedImage` turns
them), the ICC profile as the file carried it, metadata as ordered text
keys and values (`Comment`, `HotspotX`, `HotspotY`, `ColorSpace`...),
and the format, bits per pixel and alpha it came with. Sizes above
65535 a side or 128 million pixels are refused before anything is
allocated, so a lying header never asks for gigabytes.

**Animation.** A `TAnimatedImage` is an image whose own pixels are its
first frame as seen, with a list of `TImageFrame`s (a picture of its
own, an offset, a delay in milliseconds, a disposal: left, cleared to
transparent or put back as before; a blend: replacing or drawn over by
alpha) and a loop count (0 for ever). These are GIF's and APNG's rules
alike. `TFrameCompositor` keeps the canvas and draws frame after frame
on it, keeping a copy of the canvas only while a frame asks to be put
back, so a picture box plays a GIF by calling `NextFrame` on a timer;
`CompositeFrames` gives every frame whole.

**Codecs.** `TImageDecoder` says from a file's first bytes whether it is
its format (`CanDecode`) and turns the file, in memory, into an image;
`TImageEncoder` writes one, with a quality and bits per pixel.
`Image.StandardCodecs` registers the library's formats, the headerless
DIB last since only its header's shape gives it away. `Image.Files` is
the convenience layer: `LoadImage` from a file name, a stream or
`TBytes` (`ImageLoadApplyOrientation` turns photographs upright),
`TryLoadImage`, `SaveImage` and `EncodeImage` in a format, errors as
`EImageError` with a reason (unknown format, cut short, malformed,
unsupported, needs PNG (only without the PNG decoder registered), too
large, no encoder, the file). Decoders read
through `TImageByteReader`, whose every read is checked against the
data, so headers that lie raise "cut short" instead of reading past the
end. `ScaleImage` and `ThumbnailImage` use libdrawing's smooth scaling
(area averaging when shrinking).

**Formats.**

- *BMP and DIB* (`Image.Bmp.*`): 1, 4, 8, 16, 24 and 32 bits; the OS/2
  core header, the 40-byte one, V2 and V3 (masks and alpha in the
  header), V4 and V5 (colour space, an embedded profile); RLE4 and RLE8
  with moves (pixels skipped are transparent); BITFIELDS and
  ALPHABITFIELDS with masks of any width (a value of N bits scaled to
  0-255 by rounding); lines from the bottom up or the top down. A 32-bit
  picture without masks takes its fourth byte as alpha unless it is
  zero everywhere. Writing: 24 bits (a 40-byte header) or 32 bits (a V5
  header with an alpha mask); a DIB is the same without the file header,
  as the clipboard holds it.
- *ICO and CUR* (`Image.Ico.*`): `TIconDirectory` reads the entries,
  taking each one's real size and depth from the entry itself, and
  picks the one for a size and scale (`NearestEntry`: the same size,
  else the smallest larger, else the largest; the deepest of equal
  sizes). DIB entries have their 1-bit mask applied unless they carry
  alpha. PNG entries are recognised (size from their header) and decoded
  through the registry (`DecodeEmbeddedImage`) by the PNG decoder, the
  icon code knowing nothing of PNG (a program that registers codecs of
  its own without PNG gets "needs PNG"). Cursors' hotspots go into the
  entries and the metadata. Writing: several sizes in one file, 32-bit
  entries with alpha and a mask.
- *GIF* (`Image.Gif.*`): 87a and 89a, LZW (codes growing to 12 bits, the
  table started again on a clear code, a code that cannot be stops the
  frame there), global and local palettes, interlacing, transparency,
  the graphic control extension (delay, disposal), NETSCAPE2.0 and
  ANIMEXTS1.0 loop counts, comments; every image a frame. A file cut
  short keeps the frames decoded so far (the last as far as its data
  went). Writing: one frame, exact up to 256 colours, else a fixed 6 x 7
  x 6 palette.
- *JPEG* (`Image.Jpeg.*`): baseline and extended sequential and
  progressive DCT, 8-bit, Huffman coding, any sampling factors
  (libjpeg's smooth upsampling for 2:1 and 2x2, replicated otherwise),
  restart markers, greyscale, YCbCr, RGB, CMYK and YCCK (Adobe's
  inverted CMYK), JFIF density as the resolution, the EXIF orientation,
  ICC profile chunks put together, comments. The inverse DCT is
  libjpeg's accurate integer one (a block with only its DC term filled
  directly); a 12 megapixel photograph decodes in about 150 ms on the
  host. A file cut short keeps the blocks decoded (the rest mid grey).
  Arithmetic coding, 12-bit samples and lossless JPEG are refused as
  unsupported. Writing: baseline 4:2:0 with the standard tables scaled
  by quality, with the density, orientation and profile.
- *PNG and APNG* (`Image.Png.*`, with libcompression): every colour
  type at every depth (grey 1 to 16 bits, RGB, palette, grey and
  alpha, RGBA), Adam7 interlacing, the five filters, tRNS (palette
  alphas, or a grey or RGB colour compared at the file's own depth).
  Every chunk's CRC is checked (`Image.Png.Chunks` lists the chunks
  without copying them); an unknown critical chunk is unsupported.
  The image data is decompressed as it is read: the IDAT (or fdAT)
  chunks go into a `TInflater` one after another
  (`Image.Png.DataStream`), each line comes out into one of two line
  buffers, is unfiltered in place against the other and turned into
  colours straight into the picture (`Image.Png.Pixels`; an
  interlaced pass writes every n-th pixel where it belongs), with
  nothing allocated per line. Samples under 8 bits are multiplied out,
  16-bit ones rounded to the nearest 8-bit value ((V x 255 + 32767)
  div 65535, where Pillow takes the high byte). Ancillary chunks
  (`Image.Png.Ancillary`): tEXt, zTXt and iTXt into the metadata (as
  UTF-8, the keyword the key), pHYs as the resolution, iCCP as the
  profile (decompressed), gAMA, cHRM, sRGB and tIME as metadata, eXIf
  as the orientation; an ancillary chunk that makes no sense is passed
  over. An APNG (`Image.Png.Animation`) is a `TAnimatedImage` whose own
  pixels are the default image (what a viewer that does not animate
  shows): its frames carry offsets, delays (the fraction in
  milliseconds; a denominator of 0 is hundredths), dispose ops (a first
  frame's "previous" clears) and blend ops, the loop count is acTL's;
  the default image is the first frame when an fcTL comes before IDAT,
  otherwise the frames follow it. Sequence numbers are checked; a frame
  that is broken or cut short ends the animation there, keeping the
  frames before it. Writing (`Image.Png.Writing`): the smallest colour
  type that keeps every pixel (`Image.Png.ColorTable` counts them in a
  small hash table): 8-bit grey when grey and opaque, a palette of 1,
  2, 4 or 8 bits (translucent entries first, so tRNS is short) up to
  256 colours, grey and alpha, RGB or RGBA (or RGB or RGBA when asked
  for with 24 or 32 bits per pixel); each line of a true colour or
  grey picture filtered the five ways and the cheapest kept (the sum
  of the bytes as signed numbers, libpng's heuristic), palette lines
  unfiltered; compressed as the lines are made, at the zlib level asked
  for (`TPngEncoder.CompressionLevel`, 6 by default), into IDAT chunks
  of up to 256 KiB (`Image.Png.DataWriter`); the profile, sRGB, the
  resolution, the orientation (eXIf) and the metadata as tEXt (iTXt
  when not ASCII). A `TAnimatedImage` is written as an APNG, its first
  frame the default image when it covers the canvas with the image's
  own pixels.
- *TIFF* (`Image.Tiff.*`, with libcompression): little and big endian,
  classic TIFF and BigTIFF, strips and tiles, planar configuration 1
  and 2; compression none, PackBits, LZW (TIFF's, and the old style
  with its reversed bit order, told apart as libtiff does), deflate (8
  and Adobe's 32946, through `TInflater`) and new-style JPEG (7): each
  strip or tile is JPEGTables without its EOI followed by the chunk
  without its SOI, decoded by the JPEG decoder with the colour
  transform the photometric interpretation says
  (`DecodeJpegImageWithTransform`); the horizontal predictor on 8- and
  16-bit samples; fill order 2. Samples of 1, 2, 4, 8 and 16 bits
  (16-bit ones rounded as PNG's are) as white- or black-is-zero grey,
  RGB, a palette (its 16-bit colour map's high bytes), CMYK (inks not
  inverted, as JPEG's), and YCbCr with 1, 2 or 4 times subsampling
  (libtiff's fixed-point conversion); extra samples as unassociated
  alpha, or associated alpha divided out. Orientation, resolution
  (centimetres turned into inches), the ICC profile (tag 34675) and
  ImageDescription, Software and DateTime (`Description`, `Software`,
  `DateTime`) go into the image. Pages are not frames, having no
  delays and sizes of their own: a file decodes as its first page with
  `PageCount` in the metadata when it has more, and `TiffPageCount` and
  `DecodeTiffPage` (`Image.Tiff.Codec`) pick any page; a directory chain
  that loops is one page. Fax compression (`Image.Tiff.Ccitt`, codes in
  `Image.Tiff.CcittCodes`): CCITT RLE (2), Group 3 (3, T.4, one- and
  two-dimensional rows after EOLs, with or without fill bits) and
  Group 4 (4, T.6), white runs as 0 bits as libtiff gives them; where
  the data breaks off the rest is white, the uncompressed mode is
  refused. Floating point samples (`Image.Tiff.FloatSamples`) of 16
  and 32 bits, with or without the floating point predictor (3), are
  light from 0 to 1, tone mapped to 8 bits: a page whose brightest
  colour sample is above 1 is scaled down by it, then clamped, NaN as
  0. Old-style JPEG (6, `Image.Tiff.OldJpeg`): a whole stream at
  JPEGInterchangeFormat decoded as one picture, or a JPEG stream a
  strip or tile (tables from JPEGInterchangeFormat if they are there);
  tables only in JPEGQTables and the like are refused. Signed samples,
  CIELab and JPEG or subsampled YCbCr in separate planes are refused as
  unsupported. Writing
  (`Image.Tiff.Writing`): 8-bit RGB, or RGBA (unassociated alpha) when
  a pixel is not opaque, uncompressed, LZW or deflate with or without
  the predictor, in strips of about 64 KiB, with the resolution,
  orientation, profile and the three texts; `EncodeTiffPages` writes
  several pages, the registered encoder one, deflate with the
  predictor.
- *WebP* (`Image.WebP.*`, with libcompression's Huffman code builder
  for writing): the RIFF container (`Image.WebP.Container` lists the
  chunks without copying; a chunk cut short ends the list) in its
  simple form (one VP8 or VP8L chunk) and extended form (VP8X with the
  canvas size, ICCP as the profile, EXIF's orientation, XMP as the
  metadata key `XML:com.adobe.xmp`, ALPH, ANIM and ANMF). Lossless
  (`Image.WebP.LosslessDecoder`, RFC 9649): the four transforms
  (predictor with its fourteen modes per tile, colour, subtract green,
  colour indexing with 1, 2, 4 or 8 bits per index), the colour cache,
  meta prefix codes (groups of five codes chosen per tile; only the
  groups some tile uses get tables), LZ77 with 2-D distance codes, and
  canonical prefix codes of up to 15 bits decoded through two-level
  tables (`Image.WebP.PrefixCodes`, only complete codes accepted, as
  libwebp does). Lossy (`Image.WebP.LossyDecoder`, RFC 6386 key
  frames): the boolean decoder with libwebp's arithmetic (its sign
  bits included), segments, one to eight token partitions, 16x16 and
  4x4 intra modes and the chroma modes predicted in a work block from
  the unfiltered pixels around it (127 above the picture, 129 to its
  left), dequantisation, the Walsh-Hadamard and DCT inverse transforms
  with libwebp's shortcuts, and the simple and normal loop filters
  over the whole frame once it is decoded. `Image.WebP.YuvConversion`
  turns the 4:2:0 planes into colours with libwebp's fancy upsampling
  (line pairs, 9-3-3-1 weights) and its 14-bit BT.601 arithmetic, so a
  lossy picture comes out as libwebp (and Pillow) decodes it, pixel for
  pixel. ALPH (`Image.WebP.Alpha`): raw or a headerless VP8L stream
  (alpha in green), the horizontal, vertical and gradient filters; the
  level reduction is only a hint. An animation is a `TAnimatedImage`:
  ANMF offsets (in two pixel steps), durations, dispose to transparent
  or not, blend by alpha or replace; ANIM's loop count and background
  colour (kept, not drawn, as libwebp's own decoder ignores it); a
  frame that is broken or cut short ends the animation there, keeping
  the frames before it, and so does one past a budget of 512 million
  pixels for all the frames together (a few bytes of VP8L can describe
  a large frame of one colour). libwebp blends translucent frame pixels with
  coarser rounding than libdrawing, so such frames as seen may differ
  slightly (most where both pixels are nearly transparent). The
  metadata key `Compression` says `lossy`, `lossless` or `lossy and
  lossless`. Writing (`Image.WebP.Writing`) is lossless: green
  subtracted, a predictor mode per 16x16 tile (the one leaving the
  smallest residuals), LZ77 through hash chains with 2-D distance codes,
  one group of prefix codes (`Image.WebP.LosslessEncoder`,
  `Image.WebP.PrefixCodeWriting`, `Image.WebP.BackwardReferences`);
  a simple file, or VP8X with ICCP, EXIF (the orientation) and XMP; a
  `TAnimatedImage` as ANIM and ANMF frames, every frame written whole as
  seen when one starts at an odd offset or puts the canvas back (which
  WebP cannot say). Pictures over 16384 pixels a side cannot be written
  (VP8L's limit).

- *JPEG XL* (`Image.Jxl.*`, ISO/IEC 18181, decoding only): a bare
  codestream or the container (`Image.Jxl.Container`: `jxlc`, or
  `jxlp` parts put together in order; `Exif`, `xml `, `jumb`, `jbrd`
  and Brotli `brob` boxes are named in the metadata as `JxlBoxes`,
  `jxll` and `jxli` passed over). `Image.Jxl.BitReader` reads the
  codestream's bits and field codings (U32, U64, F16, enums,
  extensions); `Image.Jxl.Headers` the size, the image metadata
  (orientation, preview, animation, bit depth, extra channels, XYB,
  colour encoding, tone mapping) and the custom transform data (the
  inverse opsin matrix, upsampling weights, `Image.Jxl.UpsamplingWeights`
  holding the defaults); `Image.Jxl.Icc` the embedded profile (entropy
  coded, then rebuilt from its header prediction, tag list and
  commands exactly as libjxl does). Entropy coding
  (`Image.Jxl.Entropy`, `Image.Jxl.Prefix`, `Image.Jxl.AnsHistograms`):
  context maps (simple or entropy coded with move-to-front), hybrid
  integer configurations, prefix codes (Brotli's, canonical, a 9-bit
  table then bit by bit) or ANS with libjxl's alias tables and its
  final state check, and LZ77 with the 120 two-dimensional special
  distances; `Image.Jxl.Permutation` decodes Lehmer coded permutations
  (the table of contents, coefficient orders). A frame
  (`Image.Jxl.FrameHeader`, `Image.Jxl.FrameDecoder`): its header, the
  table of contents (permuted or not; one section for a single group
  and pass), the LF global section, the LF groups, the HF global
  section and the pass groups. Modular data (`Image.Jxl.Modular.*`,
  `Image.Jxl.ModularFrame`): MA trees (all sixteen properties and the
  references to earlier channels), the fourteen predictors including
  the self-correcting weighted one (libjxl's fixed point arithmetic to
  the bit), and the transforms: every RCT, palettes with the implicit
  colour cubes, delta entries and their predictors, and squeezes with
  the default parameters; the global stream decodes what fits in a
  group, the LF groups the channels shifted three times or more and the
  pass groups the rest by each pass's shifts, so lossless images come
  out exact. VarDCT (`Image.Jxl.VarDct*`) follows libjxl: the
  quantizer, block context map and chroma from luma maps, LF groups
  (the LF image, adaptive smoothing, AC metadata: transforms, quant
  field, EPF sharpness), the dequantization matrices of every
  encoding, coefficient orders, AC coefficients over the passes, and
  the inverse transforms of every block size and kind (DCT 2x2 to
  256x256, 4x8, identity, AFV); then gaborish (`Image.Jxl.Gaborish`),
  the edge preserving filter (`Image.Jxl.EdgePreserving`, also for
  modular frames that ask for it), upsampling by 2, 4 or 8
  (`Image.Jxl.Upsampling`), patches (`Image.Jxl.Patches`), and XYB to linear sRGB to sRGB or YCbCr to RGB
  (`Image.Jxl.Xyb`). Noise parameters are read (`Image.Jxl.Noise`) but
  no noise is synthesized; splines are refused as unsupported (libjxl's
  encoder does not make them). Frames (`Image.Jxl.Decoder`,
  `Image.Jxl.Canvas`, `Image.Jxl.Blending`): LF frames are kept for
  the frames whose low frequencies they hold, frames saved in the four
  reference slots for later blending and patches; each regular frame,
  at its offset and crop, is blended onto the canvas with libjxl's
  modes (replace, add, multiply, alpha blending above or below with
  straight or premultiplied alpha, alpha weighted add) per colour and
  extra channel; progressive passes are all decoded (the final image).
  An animation is a `TAnimatedImage` whose frames are each the whole
  canvas (replacing, so a compositor shows them as they are), delays
  the ticks in milliseconds, the loop count the header's; a still
  image shows its last frame. `Image.Jxl.Output` brings samples to 8
  bits: integer samples of B bits as (V x 255 + (2^B - 1) div 2) div
  (2^B - 1) (exact for lossless images, 16-bit ones rounded as PNG's),
  premultiplied alpha divided out. The orientation is noted (pixels as
  stored); a lossless image with a profile keeps the profile and its
  coded pixels, an XYB (lossy) image is turned into sRGB and keeps no
  profile; `ColorSpace` (sRGB, ICC, Linear sRGB, Display P3,
  Grey...) and `JxlEncoding` (VarDCT or Modular) go into the metadata.
  A frame that fails after an animation's first ends the animation
  there. There is no encoder.

`imageinfo FILE...` prints a file's format, size, depth, alpha, frames,
orientation, resolution, profile, a WebP's compression, a TIFF's pages
and a JPEG XL file's coding, colour space and boxes.

**Colour management** (`Image.ColorProfiles`, `TImage.ConvertToSrgb`,
`LoadImage`'s `ImageLoadConvertToSrgb`) converts an image from its ICC
profile to sRGB and says what it did (`TColorConversionResult`: not
needed, done, approximate, unsupported). `Image.ColorProfiles.Reading`
reads profiles of versions 2 and 4: the header, the colorants
(rXYZ/gXYZ/bXYZ), tone curves (curv as gamma or table, para of every
function type: `Image.ColorProfiles.Curves`), kTRC, wtpt, chad, the
description (desc or mluc) and A2B0 as mft1, mft2 or mAB
(`Image.ColorProfiles.Luts`: curves, a multilinear grid, M curves, a
matrix with offset, B curves; Lab or XYZ PCS, mft2's Lab in the older
encoding). `Image.ColorProfiles.Transforms` works a profile out into
tables once: matrix/TRC RGB as three 256-entry tables to 16-bit linear
light, one 3 x 3 matrix in 16.16 fixed point through the PCS to linear
sRGB (sRGB's matrix from its primaries, adapted to D50 by Bradford, as
LittleCMS does), and a 16384-entry table back to 8-bit sRGB; grey as
one 256-entry table; a LUT as a 33 x 33 x 33 grid of 16-bit sRGB,
interpolated trilinearly. A LUT is preferred to colorants when there
are both (as LittleCMS does), and the intent is relative colorimetric.
Colorants of an old profile that add up to its media white point
rather than D50 are adapted (by chad, or Bradford from wtpt). A profile
that is sRGB itself needs nothing; a CMYK profile is not used (the
decoders have already turned the inks into RGB by the naive rule) and
the result is approximate; other colour spaces and unreadable
profiles are left alone. Without a profile, PNG's gAMA and cHRM (when
there is no sRGB chunk) make a matrix/TRC transform; 1/2.2 with sRGB's
primaries counts as sRGB. A converted image loses its profile and is
marked sRGB (`OriginalColorProfile` names what it was); an
animation's frames are converted with it. `Image.ColorProfiles.Matrices`
has the colour arithmetic (matrices, chromaticities, Bradford, Lab,
sRGB's curves).

**Resampling** (`Image.Resampling`; `ScaleImage` and `ThumbnailImage`
given a filter): box, triangle (bilinear), Mitchell-Netravali (B = C =
1/3) and Lanczos-3, in two separable passes as Pillow does them (each
output pixel takes the source about its centre, the kernel stretched
when shrinking, weights normalised), on premultiplied colours in single
precision, so transparent pixels lend no colour, and clamped. Without
a filter the scaling stays libdrawing's area averaging and bilinear.

**Tests.** libimage builds on the host with libdrawing and
libcompression, and `make image-test` (part of `make test`) runs
`tools/ImageTest` with range checks on. Its fixtures are made at build time with Python's Pillow
(`tools/ImageTest/make-fixtures.py`, `make-jpeg-fixtures.py`): BMPs of
every depth, header and compression, ICOs and a CUR, and GIFs with every
disposal are put together byte by byte, their references the pixels
they were made from (checked against Pillow's decoding where Pillow
reads them the same way); files Pillow writes and every kind of JPEG
(each subsampling, odd sizes, progressive, greyscale, restart markers,
CMYK, an orientation, an ICC profile, a 12 megapixel photograph) have
Pillow's decoding as their reference. PNGs (`make-png-fixtures.py`)
are put together chunk by chunk as PngSuite's are: every colour type
and depth, plain and interlaced, every filter, tRNS of each kind, tiny
interlaced pictures with empty passes, image data in one-byte and empty
chunks, every ancillary chunk, APNGs with every dispose and blend op
and a default image in and out of the animation, and broken files of
every kind; their references are worked out from the samples (16-bit
ones rounded) and must equal Pillow's decoding wherever Pillow reads
them the same way (frames as seen by a compositor in the script).
Lossless formats must match exactly, JPEG within 2 per channel. Writing
is checked by reading back, and every PNG and TIFF the test writes is
then decoded by Pillow (`check-with-pillow.py`) and must give the pixels it
was written from. TIFFs (`make-tiff-fixtures.py`) come from Pillow for
each compression, page and metadata, and are put together byte by byte
for big endian, BigTIFF, tiles, the predictor, old-style LZW, every
depth, planar RGBA, associated alpha, CMYK, subsampled YCbCr and JPEG
with JPEGTables, their references worked out from the samples (or
Pillow's decoding of each JPEG chunk); fax files come from Pillow with
libtiff (Group 3 one- and two-dimensional, with fill bits, Group 4,
CCITT RLE, strips, fill order 2, a page 1728 wide) and one is made
white is zero; floating point files (32-bit from Pillow with the
predictor, 16- and 32-bit RGB and grey made here with and without it,
one of high dynamic range with a NaN and an infinity) and old-style
JPEG files are made here. Colour fixtures (`make-color-fixtures.py`)
are profiles written byte by byte (Display P3 v4 with a parametric
curve and chad, Adobe RGB v2 with its D65 media white, gamma 1.8,
ProPhoto with table curves, grey v2 and v4, an mft2 to XYZ whose
colorants disagree, an mAB to Lab) in PNGs, with LittleCMS's
conversion (Pillow's ImageCms) as the reference: within 2 for
matrix/TRC and grey, 3 for LUTs (tried on mid-tones, away from the
gamut's edge where interpolations differ most); the sRGB profile must
change nothing, a Lab profile is refused, a CMYK JPEG is approximate,
and PNG gAMA/cHRM files are compared with conversions worked out in
the script. Damaged profiles must convert or be refused. Resampling is
compared with Pillow's resize (Lanczos and bilinear shrinking and
enlarging, box shrinking; within 2), and checked for flat colours, no
dark fringes at transparent edges and the kernels' values. WebPs (`make-webp-fixtures.py`)
come from Pillow (lossless with every palette size and the encoder's
fastest and most thorough settings, lossy at qualities 10 to 100 and odd
and tiny sizes, alpha, metadata, animations) and from libwebp through
ctypes when it can be loaded (the simple loop filter, sharpness, four
token partitions, one segment, raw alpha); ALPH chunks with each filter
and animations with every blend and dispose flag are put together from
their parts. Their references are Pillow's decoding (libwebp's):
lossless and lossy alike must match within one step (lossy is meant to
be exact), frames as seen too (translucent frames by premultiplied
colour), and written WebPs must give Pillow every frame as written. JPEG XL files (`make-jxl-fixtures.py`)
are made with the host's `cjxl` (left out, and the checks skipped,
without it) from pictures Pillow draws: lossless at several efforts,
with every predictor forced, palettes, grey, 16 bits, alpha, several
group sizes; VarDCT at several distances, odd sizes, resampling,
progressive, with and without the restoration filters, with noise;
lossy modular; animations (lossless and lossy, cropped frames with
offsets); an orientation, an ICC profile, metadata boxes and a JPEG
reconstruction box. Their references are `djxl`'s decoding: lossless
ones must match exactly, lossy ones within a few levels.
PNG image data is also damaged
behind correct CRCs, so the damage reaches the decompressor and the
filters. The model, surfaces, orientations, scaling, compositing and
the registry are checked on their own; and malformed, truncated and randomly damaged
files must load or give an `EImageError`, never anything worse.
