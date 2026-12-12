# Web engine memory

<!-- summary: what a page's documents and frames cost in memory: frames that do not show, decoded pixels dropped far from view, web fonts and blocker sheets once per process -->

A content process has a commit limit (510 MiB in a 2 GiB machine), and
a shop or news page loads dozens of frames into it. The section on
memory pressure in web-script-bindings.md ("Memory pressure" under
"Script bindings") says how frames are refused near the limit; this file says
what each document costs and how those costs are kept down.

## Per-document costs

**What a page's documents keep.** A page with dozens of ad frames
pays every per-document cost dozens of times, so the costs that do not
depend on a document are paid once and the ones that only painting
needs are paid only for what may be painted:

- *Frames that do not show* (no box, a zero content size, `visibility:
  hidden`, or a box farther than 2.5 viewport heights from its parent's
  viewport until it comes within one: `TDocumentLayout.FrameShown`,
  `TEmbeddedContent.SetShown`) are not styled, laid out or painted by
  their parent's layout, as other engines treat display: none frames
  and throttle frames out of view; their scripts run as before, and
  script asking for geometry lays the document out
  (`TDocumentScriptLayout`). A frame view that stops showing drops its
  images' pixels and makes the frames inside it stop showing too; one
  painted while it does not show (a whole page drawn at once) is brought
  up to date first.
- *Decoded pixels* (`Web.Layout.ImageMemory`). The image loader gives
  the sink a still raster image's file and decode limits with its
  pixels (`TLoadedImageInfo.Encoded`); the sink gives the natural size
  explicitly and the resources keep the file
  (`KeepElementImageSource`, images of 64 kB of pixels or more). After a
  layout update (and when the viewport scrolled a quarter of its
  height, a scroll container scrolled, an image arrived, or once a
  second while one waits) a sweep decodes again, on the page thread,
  the images within a viewport height of the viewport and drops the
  pixels of those farther than 2.5 that stayed so for 2 s. Dropping
  frees the pixels of the same `TImage` (`ReleasePixels`), so boxes,
  display items and the paint cache never hold a freed image, and the
  layout does not change; the box's item is made again
  (`ChangedImagePixelsOnly`: ink damage, no restyle). A box inside a
  scroll container is judged by its outermost container, a fixed or
  sticky one is always near, one without a box is far. Canvas drawImage
  decodes a dropped image first (`ElementImageWithPixels`). Animated
  images and SVG keep their pixels. `webbrowse -m -v` says how many are
  dropped and how much file data is kept.
- *Web fonts* are added to the process's library once
  (`TFontLibrary.HasWebFace`/`AddWebFace`), keyed by family, weight,
  style, unicode-range and a hash of the file (`WebFaceKey`), whichever
  frame's sheet loads them.
- *Content blocking*: the generic hiding sheet was already parsed once
  per process; a site's own hiding sheet is now parsed once per text and
  shared by the site's documents and frames (up to 64 a process,
  `TCosmeticSheets.SiteSheet`). Each document still builds its own rule
  index over them (about 290 kB a document with the default lists).
- *Style tables*: the style sharing cache starts at 64 slots and doubles
  (8192 slots, 256 kB, before), and the var() substitution cache is made
  when first used: about 350 kB less per frame document.
- *Finding what stays*: `webbrowse -m -v` lists every document object
  alive (its URL, subtree references, nodes, live ranges), every frame
  view (the document it is in and the one it shows), the loaders and
  the node objects alive, so a document kept after its page moved on
  shows up.

