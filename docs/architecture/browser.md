# Web view and browser

<!-- summary: libwebview, the browser, the browser process model -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Web view (libwebview)

libwebview (`userland/lib/webview`, `libwebview.so`, units `WebView.*`)
is `TWebView` (`WebView.Control`), a libcontrols control any program
embeds to show web pages. By default its pages run in content processes
and it shows their frames (see "Browser process model" below); the page
engine described in this section is `TWebEngineView` (`WebView.Engine`,
its parts in `WebView.Engine.*.inc`), which a content process hosts, or
the view itself as a child control in ProcessModelInProcess:

    View := TWebView.Create(Root);
    View.Align := AlignClient;
    View.OnTitleChanged := @TitleChanged;
    View.Navigate('https://example.com/');     { or LoadHtml(Html, BaseUrl) }

It owns a `TWebPage` over the program's shared network
(`WebView.Network`: one libhttp client over the system's sockets with a
cookie jar and an in-memory cache, local files allowed; a program that
wants HTTP/3 links libquic and calls `EnableHttp3`; `SetHttp3Allowed`),
a `TLayoutResourceSink`, and the active document's `TDocumentLayout`
and `TDocumentPainter` (made on the navigable's `DocumentChanged`, freed
with the document's resources before the document goes).

- **The loop on the GUI thread.** The page's `OnWake` (any thread)
  posts the view a message (`MessageWebViewWake`, once until it is
  served); the view runs tasks for at most 12 ms a turn, posts itself
  again while tasks are ready, sets a `TTimer` for the loop's next
  timer, and asks for a frame (a 16 ms timer): rendering opportunity
  (animation frames), layout, and a repaint when the paint version
  moved. A hidden view (a background tab) does not lay out. A layout
  that took longer than 25 ms runs again only after the GUI had twice
  its time to itself (`LayoutDue`): while a long page loads on a slow
  machine, input, scrolling, hit testing and painting go on against the
  last layout (boxes keep their styles alive, so the old list paints
  safely); zooming lays out at once. While CSS animations run, the next
  frame comes no sooner than twice what the last frame's work and paint
  took (`RequestAnimationFrame`; 16 ms at least), so a heavy animated
  page leaves the GUI at least half its time; any other request for a
  frame (input, a task, the page's requestAnimationFrame) brings it
  forward. A script cannot hold the thread for more than 10 s (the slow
  script watchdog, "Scripts").
- **Painting** into a backing surface of the viewport's size, copied to
  the window; only what the layout reports as changed is painted again
  (`TakeLayoutDamage`: the layout's damage rectangles, "Paint damage" in
  web-painting.md, or everything), kept as a few dirty areas
  (`WebView.DirtyAreas`) so a spinner in one corner and a placeholder in
  another stay two small paints. Scrolling the viewport moves the
  surface's rows and the dirty areas with them, and paints the strip
  that came into view and the fixed and sticky boxes that do not move
  with the page (`Web.Paint.ScrollDamage`), unless the step is not whole
  device pixels or those boxes cannot be told; the display list is not
  rebuilt for it (`DisplayListVersion`). The selection, a text field's caret and
  the bars of inner scroll containers (visible ones with overflow auto
  or scroll only) are drawn over it.
- **Scrolling**: the theme's `TScrollBar`s for the viewport (placed in
  `PlaceChildren`); the wheel (the scroll container under the pointer
  first; Shift for across; Ctrl zooms), arrows, Page Up and Down, Space,
  Home and End; dragging a selection past the edge.
- **The pointer**: hit testing for :hover and :active (an element and
  its ancestors, retained while held), the CSS cursor (the hand over
  links, the text beam over text and text fields), the hovered link's
  URL in `OnStatusText` (both read from the hit before the page's mouse
  events: a handler that reads a size lays out again and frees the hit's
  box and style; pressing and releasing keep the hit's node and element
  retained while handlers run); a click follows a link after a cancelable
  click event (`OnLinkClicked` first, with the disposition: in the
  view, a new tab for a target, a background tab for a middle click or
  Ctrl+click, a new window for Shift); a label acts on its control, a
  summary opens its details. Dragging selects text (a double click a
  word, a triple click the line), Ctrl+C copies it to the system
  clipboard, Ctrl+A selects all; a drag held past the top or bottom
  scrolls on every frame, the wheel during a drag moves its focus. The
  page gets mousemove while a button is held, the click count in
  mousedown and mouseup (`detail`), and dblclick.
  The text the page shows is indexed from the display list
  (`WebView.TextIndex`: each text run with its place, character
  positions from the font's glyph placement, a text-shadow copy once),
  which selection, copying (`SelectedText`, `PageText`) and find
  (`FindText`: after the selection, wrapping, ASCII case folded;
  scrolled into view) use. The selection is the document's
  (`TDocumentSelection`): what the user selects becomes a DOM range
  (script's getSelection sees it, selectionchange fires) and a range
  script selects is painted (`WebView.SelectionMapping`); after the
  display list changes the painted selection is found again from the
  DOM range, which the DOM kept up to date. Text in a position: sticky
  or transformed box is placed where it is shown (`WebView.TextGroups`:
  the display list's sticky and transform groups; the pointer is mapped
  into a run's group, a range's rectangles out of it at the scroll
  offset now).
  The selection lives in `TPageSelection` (`WebView.PageSelection`, no
  controls: host tools drive the same code). Its index points at the
  layout's text boxes, which a layout frees (a page's handler that reads
  a size, an animation, a frame), so the index is only read while it was
  built from the display list of the layout as it is now
  (`IndexCurrent`); a place from an older index is dropped and the
  selection found again from the DOM range. The rule for the whole
  pointer path: nothing of a hit (its box, a text run, a place in the
  text) is used after an event was fired, every element an event is
  fired at is held (retained) while it is dispatched (the hover's
  target, the target of mousemove while pressed, the pressed link,
  control and target through the click), and boxes and places are
  looked up again afterwards. (The crash after scrolling Wikipedia's
  Linux article and moving to select text was the hover reading the
  hit's box style after the link previews' mouseover handler had laid
  the page out and freed it.) A selection's range moved by script out of
  its document's tree stops being the selection (`TLiveRange.Moved`: it
  does not hold its nodes while it is one), and a removed frame's or
  image's box lets go of its content at once (a display list built from
  it while a slow layout waits drew a freed frame).
- **Animations**: each frame advances the layout's CSS animations and
  transitions and queues their events; the view asks for frames while
  any runs.
- **Animated images** (GIF, APNG, animated WebP: `<img>`, CSS
  background and list images, in frames too; `Web.Paint.AnimatedImages`,
  `WebView.Engine.ImageAnimations.inc`): the loader hands them over as
  whole frames (`Web.Loading.ImageAnimations`; url() images are
  flattened the same way by the layout sink), and each frame of the view
  copies the frame due into the image's own pixels and moves its pixel
  generation (`TDocumentLayout.AdvanceImageAnimations`, through the
  frames' layouts), so the display list comparison repaints just the
  image's box and the painter's scaled copy is made again. A timer
  brings the frame when the next image frame is due, not every 16 ms.
  The time an animation has played runs only while it is seen: the
  raster notes each animated image it drew, and an image whose last
  frame change no paint drew (scrolled away, a hidden tab, a window not
  painted) pauses where it is; a paint that draws it again asks for a
  frame and it plays on. With `ReducedMotion` (a view option, sent to
  content processes with the display options) prefers-reduced-motion
  matches `reduce` and animations show their first frame; no browser
  setting sets it yet.
- **The keyboard and forms** (`WebView.Elements`, `WebView.Forms`): Tab
  and Shift+Tab move the page's focus between links and controls
  (:focus, :focus-visible, :focus-within), Enter follows a link or
  presses a button, Space toggles; text fields and text areas take
  typing (characters, Backspace, Ctrl+V; the value attribute or the text
  area's text is the value), check boxes and radio groups toggle, a
  select opens a pop-up menu of its options, a submit button or Enter in
  a field submits the form (urlencoded, multipart or text/plain in the
  form's encoding, GET or POST, through the navigable). Number, date and time fields are typed (their text kept
  apart from the sanitized value). A range input is a slider
  (`WebView.Engine.Ranges.inc`): pressing moves the thumb to the
  pointer and dragging moves it on (input on each change, change when
  the button comes up), the arrow keys step it, Page Up and Page Down by
  a tenth, Home and End to its ends. Alt+Shift and an element's access
  key (`Web.Dom.AccessKeys`) focuses and activates it, also from a text
  field. Copy, cut and paste (the field editor's and the page's Ctrl+C)
  fire their ClipboardEvents first (`WebView.ClipboardEvents`): a
  cancelled copy or cut puts the page's text/plain on the clipboard, a
  cancelled paste inserts nothing.
- **Drag and drop** (`WebView.DragEvents`, `WebView.Engine.DragDrop.inc`,
  `WebView.Control.DragDrop.inc`): text and files dragged onto the view
  (from another program, another view, the browser's own bars) fire
  dragenter, dragleave and dragover at the element under the pointer
  and drop where they are let go, with a DataTransfer of text/plain,
  text/uri-list (text that is one address) and a drop's files; the view
  always accepts the drag as a copy and the page decides. A drop the
  page does not cancel puts files in a file input, text in a text field
  at the drop point (input `insertFromDrop`) or follows an address
  dropped elsewhere. A press on a link, an image, the selected text or a
  `draggable="true"` element that moves past the drag threshold fires
  dragstart (the page may change the data or cancel; `draggable="false"`
  stops it), one drag, then starts the system's drag of the text or the
  address (`BeginDrag`, through the browser in the content process:
  `IpcStartDrag`); the button let go fires dragend (with copy: the
  window does not report what the drop did). A press in the selection
  without a drag clears it.
- **Composed text** (`WebView.Composition`): the system has no input
  method framework, dead keys or compose key. `SetComposition`,
  `CommitComposition` and `CancelComposition` on `TWebView` (the engine's
  `...CompositionText`) let a program, or an input method later, put
  text still being composed into the focused field: compositionstart,
  then for each change compositionupdate and an InputEvent
  `insertCompositionText` with `isComposing`, compositionend at the
  commit; a cancel takes the text out (`deleteCompositionText`). The
  caret painter underlines the composed range.
- **Zoom** (Ctrl+plus, Ctrl+minus, Ctrl+0, `Zoom`): the CSS-to-device
  scale is the window's display scale times the zoom (30 % to 300 %),
  the top of the page kept; at another display scale the view lays out
  again by itself.
- **Context menus**: `OnContextMenuRequested` with what is under the
  point (link, image, selection, a text field), else a menu of its own.
- **Scripting**: on unless `ScriptingEnabled` is False (from the next
  document): libweb's `TPageScriptExecutor`, or a program's own through
  `ScriptExecutorFactory` / `DefaultScriptExecutorFactory`; the page's
  prompts come to `OnScriptAlert`, `OnScriptConfirm` and
  `OnScriptPrompt` (the page's tasks and frames wait meanwhile), its
  console to `OnConsoleMessage`.
- For hosts: `Url`, `Title`, `LoadingState`, `Favicon`, `CanGoBack`,
  `CanGoForward`, `Navigate`, `LoadHtml`, `GoBack`, `GoForward`,
  `Reload`, `Stop`, `ScrollBy`, `ScrollTo`, `OnTitleChanged`,
  `OnLocationChanged`, `OnLoadingStateChanged`, `OnFaviconChanged`,
  `OnHistoryChanged`, `OnZoomChanged`, `OnDownloadRequested`,
  `OnNavigationFailed`, `OnConfirmUnload`.

libcontrols gained what the view needed: a control's pointer shape is
asked again after it handled a move (`TControlWindow`), and
`TMenuItem.Clear`.

- **Keys to the page**: every key press is a KeyboardEvent first
  (`WebView.KeyNames`: key, code, keyCode, location and modifiers from
  the set 1 scan code and the character): keydown, keypress for a
  character, keyup on release, at the focused element (else the body);
  cancelling keydown or keypress stops what the key would do.
- **Text fields** (`WebView.TextEditing`, the actions keys map to in
  `WebView.FieldEditing`, which has no libcontrols in it so host tools
  and tests type the same way): the value and its selection
  live in the DOM's form control state; characters replace the
  selection at the caret, Backspace and Delete (with Ctrl a word), the
  arrows (Ctrl by word), Home and End (in a text area by line; Up and
  Down move between lines), Shift extends the selection, Ctrl+A, Ctrl+C,
  Ctrl+X and Ctrl+V, maxlength and readonly; each edit fires an
  InputEvent with its inputType; Enter in a field is implicit
  submission (the form's first submit button, else the form:
  `DefaultButtonOf`, `SubmitFormIn` in `WebView.Forms`; a form out of
  the document is not submitted), in a text area a line break; change fires when the focus leaves a field
  whose value changed; the caret is drawn where the selection's focus
  is.
- **Script's layout questions** go to a `TDocumentScriptLayout` over the
  view's layout and painter (getBoundingClientRect, scrolling,
  elementFromPoint, getComputedStyle).

A control, a clicked element and a submitted form are held across their
click and submit events (the page's listeners may remove them or move
the focus, which releases the focused element); the field being edited
is held for the length of an edit.

Frames (`WebView.Control.Frames.inc`): the pointer is hit tested through
frames (`HitTestThroughFrames`), so hover (up through the iframe into
the parent), active, cursors, link status, clicks, focus, the caret,
keys and the text editor work on the frame's document, each element's
states going to its own document's layout; links and forms in a frame
navigate the navigable their target chooses (the frame itself by
default; _top, _parent, a name; _blank or an unknown name a new tab);
the wheel scrolls the innermost container, then the frame's viewport,
then outwards. The view fires MouseEvents (`WebView.MouseEvents`:
mousedown, mouseup, click, mousemove, mouseover, mouseout,
contextmenu, with client coordinates in the target document's own
viewport, page offsets, offsetX/Y, button, buttons, detail and
modifiers); a cancelled mousedown keeps the focus and selection. Each
mouse event with a pointer event comes after it (the mouse is pointer
1: pointerdown, or pointermove for a second button; pointerup, or
pointermove while a button is still held; pointermove, pointerover,
pointerout, pointerenter, pointerleave); a cancelled pointerdown holds
mousedown, mousemove and mouseup back until the pointer is up. Before
each pointer event the document's pending pointer capture becomes its
capture (lostpointercapture, gotpointercapture); while an element has
it the down, move and up events go to it and the boundary events wait;
it is released after pointerup. mouseenter and mouseleave (with their
pointer events) fire where the hovered chain changes, after mouseout
and after mouseover.

**What a browser's menus and dialogs ask** (for the Firefox 3.6 style
chrome; every one works in both process models, through the protocol's
version 2 messages in a content process, on `TWebEngineView` in the
program; the types are in `WebView.Types`, re-exported by
`WebView.Control`):

- **Session history.** `HistoryEntries: TWebHistoryList` (`Url`,
  `Title`, oldest first) and `HistoryIndex` (the current entry's index,
  -1 none), up to date when `OnHistoryChanged` fires (which a title
  change fires too); `GoToHistoryOffset(-2)` goes two back, across
  sites and processes; `RestoreHistory(Entries, Index)` restores a
  session into a fresh view (`Entries[Index]` is loaded, the others
  load when gone to). In a content process the view's history is the
  entries of the sites it left (`FBackEntries`), the process's own
  session history (all of one site, the entries and current index
  coming with every `IpcHistoryState`) and the entries it left going
  back (`FForwardEntries`) (`WebView.Control.History.inc`). An offset
  within the process's own history is its traversal
  (`IpcGoToHistoryOffset`); any other is a jump: the run of entries of
  the target's site around it goes to a view of that site's process
  (`IpcRestoreHistory`: libweb's new `TNavigable.RestoreSession` makes
  them the history, with no documents yet, and loads the target as a
  traversal), the rest become the back and forward lists. Reload after
  a crash restores the history it had that way. The entries of sites
  left are not documents kept alive (no back-forward cache): going back
  to one loads it again, its scroll position and pushState state lost.
- **Find.** `OnFindDetails(Needle, Found, Wrapped, MatchCount)` fires
  with `OnFindResult`: whether the search went past the end (or the
  start) and on from the other end, and the matches in the page (-1
  past 100000; `TPageTextIndex.FindWrapping`, `AllMatches`).
  `SetFindHighlight(Needle, MatchCase)` paints every match in a soft
  yellow under the selection (`WebView.Engine.Find.inc`: the matches
  are found again whenever the text index is built again, and only
  those on the screen are measured; device pixels from the CSS
  rectangles at the device scale); '' or a new document clears it.
- **Context menus.** `TWebContextInfo` gained `BackgroundImageUrl` (the
  nearest background-image of the element or its ancestors, resolved),
  `IsEditable` (a text field, a text area or contenteditable content),
  `FrameUrl` (the frame document's URL when the point is in a frame)
  and `CanCopy`; `ImageUrl` is resolved now.
- **Printing.** `PrintToPdf(Settings)` answers once on `OnPrinted`
  with the PDF bytes and the document's page count (nil, 0: nothing
  printed; also when the content process ends before answering).
  `TPrintSettings` (`WebView.PrintSettings`, no controls): paper (A4,
  Letter, Legal, A5, A3), orientation, margins in points, scale in
  percent, background graphics, the header's and footer's left, centre
  and right fields (blank, title, URL, date, page number, page n of m),
  a page range and whether the page's `@page` size and margins win. The
  engine (`WebView.Engine.Printing.inc`) fires `beforeprint` at the
  window, lays its own layout out for print media at the page box's
  width (`WebView.PrintJob`, see web-layout.md's Printing), writes the
  PDF, lays it out for the screen again where it was scrolled to and
  fires `afterprint`. `window.print()` reaches the host as
  `OnPrintRequested` (the engine's `OnPrintRequested`, through
  `TScriptEnvironment.PrintRequested`; frames forward it to the page and
  a sandboxed frame without modals is refused); the host shows its print
  dialog later, not inside the script. In a content process the request
  is `IpcPrintToPdf` (settings converted by `WebView.PrintWire`) and the
  page's call is `IpcPrintRequested`.
- **Page Info.** `RequestPageInfo` answers once on `OnPageInfo` with a
  `TWebPageInfo` (`WebView.PageInfo`, no controls): URL, title,
  referrer, content type, encoding, the rendering mode ('Standards
  compliance mode' or 'Quirks mode'), Last-Modified as sent, the meta
  elements (name, http-equiv, property or charset with the content),
  the media (`Image` with its alt text, `Background`, `Icon`, `Input
  image`, with their sizes as laid out in CSS pixels) and the counts of
  forms and links. libweb's documents now keep their referrer (also
  `document.referrer`) and Last-Modified, and a text or image
  document's content type is the response's.
- **Display options.** `ImagesEnabled` (from the next document: the
  navigable's `LoadImages`), `TextOnlyZoom` (Zoom scales font sizes, not
  CSS pixels: libcss's media environment has a `TextZoom` that
  multiplies the absolute part of every font size - lengths and
  keywords - while em, percentages and rem follow the zoomed sizes;
  `TDocumentLayout.SetTextZoom`), `AuthorStylesEnabled` (False is "No
  Style": the document's sheets and style attributes are not used, the
  user agent's sheet and presentational hints are;
  `TDocumentStyler.AuthorStylesEnabled`, `TDocumentLayout.SetAuthorStylesEnabled`;
  applies at once), `EncodingOverride` (an encoding label, '' to
  detect: the navigable's `EncodingOverride` is taken as the response's
  charset, so it is certain and a meta charset does not change it; a
  byte order mark still wins; setting it reloads) and
  `SupportedEncodings` (libweb's `SelectableEncodingNames`: every
  encoding it decodes but replacement and x-user-defined, UTF-8 first).
  These apply to the top document's layout; frames keep their own.
- **Pop-ups.** libweb now has `window.open(url, target, features)`:
  `_self` navigates the window; a named frame or `_top`/`_parent` is
  navigated by the engine; anything else goes to the host as a link for
  a new tab (a new window when features were given) through
  `OnLinkClicked`. It returns null even when a tab was opened (the new
  tab may be another process's: no WindowProxy across them); a
  sandboxed frame needs allow-popups. With `PopupsBlocked` a window.open
  without a user gesture (a click or a key in the last second, one
  window per gesture) is refused and its URL told to `OnPopupBlocked`.
- **The network** (`WebView.Network`, the browser process's, so for
  every view): `SetPrivateBrowsing` (a fresh cookie jar, HTTP cache,
  HSTS store and local storage in memory; turning it off empties them
  and brings the usual ones back; pages open across the switch keep
  what they already read, so a browser closes or reloads them),
  `SetWorkOffline` (every exchange fails at once with 'offline', in
  libhttp's client; fresh cache entries are still served),
  `ClearHttpCache`, `HttpCacheBytes`, `SetHttpCacheLimit`, `ListCookies`
  (`TCookieInfo`: host, name, value, path, expiry, Secure, HttpOnly),
  `RemoveCookie`, `ClearCookies`, `SetCookiePolicy` (accept, refuse,
  refuse third-party, with allowed and blocked hosts that cover their
  subdomains, the longest matching one deciding, a blocked one winning
  a tie: libhttp's `Http.CookiePolicies`, applied by the jar when
  storing and when sending), `ClearWebStorage`, `ClearHsts`,
  `ConnectionSecurityOf(Url)` (the protocol, cipher and certificate
  chain of the last TLS connection to its host and port: libhttp's
  `Http.ConnectionSecurity`, recorded by every TLS handshake; not yet
  for HTTP/3) and `SystemTrustSummaries` (the system trust store's
  certificates; libtls's `Tls.SystemTrust.SystemTrustSummaries`).
  Certificates are `TCertificateSummary` (libtls's
  `Tls.CertificateSummaries`): subject and issuer as distinguished
  names, common name, organization, validity, serial number and SHA-256
  fingerprint.

Not yet: the drop's effect told to dragend, a drag image, drag events
while the system's drag is under way (one drag only),
KeyboardEvent.isComposing, an input method calling the composition
API, Tab moving into frames;
WindowProxy objects for windows window.open made; text zoom, No Style
and the encoding override in frames.

## Browser

`browser` (`userland/apps/browser`, installed as `/app/browser`) is Tuxcat,
the web browser: "Tuxcat" in the Internet category, its window titles,
menus and About box, with the `app-web-browser` icon (also
`app-tuxcat`), a tuxedo cat drawn by `userland/data/icons/iconkit/cats.py`
like the rest of the set. It is a web browser on libwebview (its pages in content processes: "Browser process
model" below), linked with libquic for HTTP/3. Its chrome - the windows,
menus, toolbars, dialogs, history, bookmarks, downloads and settings -
lives in the browser process, laid out and used as browsers were before
they folded their menus away, in the system's own artwork and both
themes (Sunrise's golden bands, Classic's raised faces).

**The window** (`Browser.MainWindow`, its parts in
`Browser.MainWindow.Tabs.inc`, `.Commands.inc` and `.Views.inc`), top
to bottom:

- the menu bar (`Browser.MenuBar`): File, Edit, View, History,
  Bookmarks, Tools and Help with the items, access keys and shortcuts of
  old (listed in the unit); View > Toolbars hides it, and while hidden
  Alt, F10 or a heading's access key shows it for as long as a menu is
  in use (libcontrols' `TMenuBar.AutoReveal`);
- the Navigation Toolbar and the Bookmarks Toolbar (`Browser.Toolbars`
  over libcontrols' `TToolbox`): Back and Forward (a held or right press
  drops their entries down: `DropDownOnHold`), Reload, Stop, Home, the
  location bar, the search bar; the bookmarks toolbar's items
  (`Browser.BookmarksToolbar`: the Bookmarks Toolbar folder, folders as
  menus, a ">>" menu for what does not fit, drag a page's site button
  or a URL onto it to bookmark it, drag a bookmark along it to move it,
  a context menu with New Bookmark/Folder/Separator, Delete,
  Properties). View > Toolbars > Customize... shows the palette under
  the toolbars: every item is dragged between the toolbars and the
  palette (Downloads, Print, New Tab, New Window, History, Bookmarks,
  Cut, Copy, Paste, Zoom In and Out, Full Screen, separators, spaces);
  Show: Icons / Icons and Text / Text, Use Small Icons, Restore Default
  Set; the arrangement is the settings NavigationItems and
  BookmarksItems;
- the tab strip under the toolbars (`Browser.TabStrip`): icon or a
  turning ring, title, close button; the new tab button after the last
  tab, the list of all tabs at the right, arrows and the wheel when
  tabs no longer fit at 100 units; drag a tab along to reorder it, down
  off the window to give it a window of its own, or onto another
  window's tab strip to move it there (`MoveTornTab`: the `TWebView`
  itself is reparented into the other window, `AdoptTab`, so the page
  goes on live - its content process connection, scroll position, form
  text, history and scripts; nothing loads again; a window's only tab
  moves only onto another window, which closes the emptied one, not
  remembered among closed windows); a double click on the empty part opens a
  tab; the tab context menu (New Tab, Reload Tab, Reload All Tabs, Close
  Other Tabs, Bookmark This Tab, Bookmark All Tabs..., Undo Close Tab,
  Close Tab);
- the sidebar (`Browser.Sidebar`, Ctrl+B and Ctrl+H): the bookmarks or
  the history by day, with a search box;
- the pages (a web view per tab), the find bar (`Browser.FindBar`: close,
  Find, Next, Previous, Highlight all, Match case, "Phrase not found",
  "Reached end of page, continued from top") and the status bar
  (`Browser.StatusBar`: link targets and what is loading, a progress
  meter, Offline, the downloads running, the zoom when not 100 %, the
  lock of a secure page).

The title is the page's, with "(Private Browsing)" while browsing
privately. Every command has a number (`Browser.Commands`) that menu
items, toolbar buttons, keys and context menus run
(`TBrowserWindow.RunCommand`); menus check and enable their items as
they open. Keys without an item are hidden items with accelerators
(Ctrl+Tab, Ctrl+1 to 9, Ctrl+L, F6, Alt+D, Ctrl+K, Ctrl+R, Ctrl+F5,
Ctrl+Shift+T, Ctrl+G, Shift+F3...).

**The location bar** (`Browser.LocationBar`): the site identity button
(the page's icon; for https a lock and the host on a band; a click
opens `Browser.IdentityPopup`, who verified the site from the browser's
own TLS connection, with More Information... to Page Info; dragging it
drags the page's address), the address, the drop-down of pages visited
last, the star (filled when bookmarked: a click bookmarks the page in
Unsorted Bookmarks and opens `Browser.BookmarkPanel` - name, folder,
tags, Remove Bookmark, Done). Typing shows the suggestions
(libcontrols' `TSuggestionPopup`: title over address, a star and the
tags of bookmarks), ranked by `Browser.AwesomeBar` (every word in the
title, address or tags; frecency from the visits and their age,
bookmarks weighed up, words at word starts and typed text an address
begins with ranked first; ^ * + @ # narrow them; the Privacy setting
chooses history, bookmarks, both or nothing). Up and Down walk them,
Enter goes (Alt+Enter in a new tab, Ctrl+Enter www.-.com,
Shift+Enter .net). A first word that is a bookmark's or an engine's
keyword goes there (`Browser.Keywords`), else `Browser.Addresses`
decides.

**Searching** (`Browser.SearchEngines`, `Browser.SearchBar`,
`Browser.SearchEngineDialog`): DuckDuckGo, Wikipedia (English), Google
and Bing ship with the browser, but none is chosen until the user picks
one in the search bar's menu or Options > Main, so nothing typed is
sent anywhere by default: the search bar opens its engine menu instead
of searching, and words in the location bar give a page saying they
are not an address and how to choose an engine. Manage Search Engines
orders, removes (shipped ones are remembered as removed), adds (name
and a URL with %s) and gives keywords, kept in searchengines.txt; the
chosen engine is Browser/SearchEngine, its URL Browser/SearchUrl.

**What the windows share** (`Browser.Application`, `BrowserApp`): the
settings, history, bookmarks, downloads, engines, saved passwords, the
console log and the about pages; the windows (New Window, a window
from a torn-off tab or a closed one brought back; the last one closed
ends the browser, after asking about several tabs; a request to end
from the system ends it without asking); the session.

**Kept in the profile** (~/.settings/browser, `Browser.Profile`; files
written whole through a temporary file, `Browser.TextFiles`):

- history.txt (`Browser.History`): a line per visit; places grouped by
  URL with visit counts, search, since a time, recent, forget a page, a
  site or everything since a time, age groups (Today, Yesterday...);
- bookmarks.txt (`Browser.Bookmarks`, format 2): the Bookmarks Toolbar,
  Bookmarks Menu and Unsorted Bookmarks folders and their folders,
  bookmarks (name, URL, tags, keyword, description, when made) and
  separators; the old format is read into the toolbar folder;
- session.txt (`Browser.SessionStore`): the windows (place, tabs with
  their entries and zoom, the chosen tab), the recently closed tabs (10)
  and windows (3), and whether the browser was running: saved two
  seconds after a change and at the end; at the next start a session
  left running (a crash) or the startup setting "Show my windows and
  tabs from last time" brings it back (`TWebView.RestoreHistory`);
- downloads.txt, searchengines.txt, passwords.txt
  (`Browser.Passwords`; not encrypted), storage/ (local storage).

**Private browsing** is the whole browser's, as it was then: Tools >
Start Private Browsing puts the session aside, closes the windows,
switches the network to in-memory cookies, cache, HSTS and storage
(`SetPrivateBrowsing`) and keeps no history; Stop drops all that and
brings the session back. "Automatically start in a private browsing
session" starts that way.

**Windows and dialogs:**

- Options (`Browser.Options`, libcontrols' `TPreferencesWindow`: a row
  of pane icons, OK, Cancel, Help) with the panes `Browser.Options.Main`
  (startup, home pages with Use Current Pages and Use Bookmark...,
  downloads folder, Downloads window, the search engine),
  `.Tabs`, `.Content` (pop-ups, images, JavaScript and its Advanced
  switches, default font, languages), `.Applications` (what downloads
  of each type do: save or ask), `.Privacy` (remember, never or custom
  history; cookies with exceptions and Show Cookies...; clearing on
  close and what; location bar suggestions), `.Security` (passwords,
  Saved Passwords...), `.Advanced` (General, Network with Connection
  Settings, HTTP/3 and the cache with Clear Now, Update, Encryption with
  View Certificates: libtls's trust store); the sub-dialogs are in
  `Browser.Options.Dialogs`. Every option is a setting of group Browser
  (`Browser.Settings` lists them); OK applies them to every window at
  once (scripts, images, pop-ups, HTTP/3, cookie policy, cache size).
- the Library (`Browser.LibraryWindow`): Back and Forward, Organize,
  Views, Import and Backup (export to the HTML bookmarks format, backup
  and restore), search; the tree (History and its days, Tags, All
  Bookmarks with its folders), the list with columns (Name, Tags,
  Location, Most Recent Visit, Visit Count; sorted by a header click),
  the details (name, location, tags, keyword, description) kept as
  typed; bookmarks dragged onto a folder move there.
- Downloads start from a navigation whose response is an attachment or
  a type the engine cannot show (the tab stays on its page, above), and
  from a link with the `download` attribute (`Web.Navigation.DownloadLinks`:
  of the page's own origin over http(s) or file, not in a frame
  sandboxed without allow-downloads, as Firefox: the attribute's value
  is the file name, cleaned of folders; another origin's link is
  followed and its response decides).
- Downloads (`Browser.DownloadsWindow`, `Browser.Downloads`): newest
  first with progress, speed and time left; Pause and Resume (a Range
  request; a server sending everything starts again), Cancel, Retry,
  Open, Show in Folder (the file manager, `Browser.Launch`), Remove,
  Clear List, search; the list survives restarts.
- Printing (`Browser.Printing`, `Browser.PrintDialog`,
  `Browser.PrintPreview`). The system has no printers, so a print is
  saved as a PDF. File > Print... (Ctrl+P, the toolbar's Print, and the
  page's `window.print()`) shows the system's print dialog
  (`Controls.PrintDialog`): the printer (Save as PDF), the range (all
  pages, the current page, or pages such as "1-3,5"), copies and
  collation, the printer's preferences (orientation, page order, paper)
  and an Options page of the browser's own (scale, background colours
  and images - off by default, as in Firefox -, the page's own `@page`
  size and margins); Apply keeps the choices for the session without
  printing. File > Page Setup... is the system's page setup dialog
  (`Controls.PageSetupDialog`: paper and source, orientation, margins in
  the user's units, the header's and footer's three fields each a choice
  of title, address, date, page, page of pages or nothing, the page's
  picture, Printer...) with the same options under it. Print asks the
  view for the PDF (the range, copies, collation and order travel in the
  print request: `TIpcPrintRequest`'s `PageRanges`, `Copies`, `Collate`,
  `BackToFront`, protocol version 10 (11: 237 `IpcNavigationAborted`, a
  navigation ended without a document); `WebView.PrintJob` lays the pages
  out in `PrintedPages`' order) and a save dialog (in Downloads, named
  after the title) writes it. Paper sizes and page ranges are
  libconfiguration's (`Configuration.PaperSizes`,
  `Configuration.PageRanges`). File > Print
  Preview opens a window with Firefox 3.6's preview toolbar (Print...,
  Page Setup..., first, previous, next and last page with "Page n of
  m", the scale, portrait or landscape, Close; Page Up, Page Down, Home,
  End, Escape); it shows the pages of the same PDF drawn by libpdf, so
  it is what Print saves, and prints again when the scale, orientation
  or page setup change. The settings are the session's (not saved;
  the range and copies only for the print they were chosen for).
  Replies come back by view (`PrintArrived`) to whoever asked; dialogs
  that follow a reply run from a timer, after the content process's
  message or the page's script.
- Page Info (`Browser.PageInfo`): General (address, type, render mode,
  encoding, referrer, modified, meta tags, forms and links), Media
  (images with a preview and Save As...), Permissions (cookies for the
  site), Security (identity, visits, cookies, passwords, the connection,
  View Certificate); the page's process answers `RequestPageInfo`.
- Page Source (`Browser.PageSource`, `Browser.SourceColoring`): the
  source fetched again (from the cache when it is fresh) and coloured,
  in a web view of the browser's own; wrap long lines, save.
- Error Console (`Browser.ErrorConsole`, `Browser.ConsoleLog`): every
  tab's console messages and script errors, All/Errors/Warnings/Messages,
  a filter box, Clear.
- Clear Recent History (`Browser.ClearHistory`), the bookmark dialogs
  (`Browser.BookmarkDialogs`: Properties, New Bookmark, New Folder,
  Bookmark All Tabs), About Browser (`Browser.AboutDialog`), Open
  Location when the location bar is hidden (`Browser.InputDialog`).
- The browser's own pages (`Browser.AboutPages`): about:home,
  about:history, about:bookmarks, about:downloads, about:help (Help
  Contents), about:support (Troubleshooting Information: version, user
  agent, content processes, sandbox, protocol version, network state),
  about:addons, about:privatebrowsing, about:license.

**Context menus** (`Browser.MainWindow.Views.inc`): links (Open Link in
New Window and Tab, Bookmark This Link, Save Link As..., Copy Link
Location), images (View Image, Copy Image Location, Save Image As...,
Set As Desktop Background: saved to ~/Pictures and written to
Desktop/Wallpaper, which the desktop watches), a selection (Copy, Select
All, Search for "...", View Selection Source), form fields (spelling,
Undo, Cut, Copy, Paste, Delete, Select All), the page (Back, Forward,
Reload or Stop, Bookmark This Page, Save Page As..., Send Link..., View
Background Image, Select All, View Page Source, View Page Info).
Subscribe, Import, Report Web Forgery and Check for Updates are stubs.

**libcontrols gained** for it: `TToolButton` drop-down menus
(`DropDownOnHold`, `DropDownArrow`, `DropDownWhole`), its own image
list, icon size and caption below; `Controls.CustomToolBars` (the
toolbox, customizable toolbars, flexible items) and
`Controls.ToolbarPalette`; `Controls.PreferencesWindow`;
`Controls.SuggestionPopup` (a pop-up that leaves the keys to its edit
box: `TPopupWindow.TakesKeys`); `TEditBox.Borderless` and
`Placeholder`; `TMenuBar.AutoReveal`; `TMenuItem.DeleteFrom`;
`TTreeView.OnActivate`; more key codes in `Controls.Keys`.

**What it prints**, a line each, for tests (`browser.pas` lists the
older ones): tabs, tab, windows, go, location, title, state, loaded,
link, found / not-found, find-wrapped, highlight, zoom, bookmarked,
download, suggest TEXT N, back-menu N, options open / saved, library
..., customize / customize done ITEMS, page-info, page-source,
error-console N, search-engine, private on/off, session restored,
layout menu Y toolbars Y tabs Y content Y status Y, exit. The lines
quote page titles, addresses and file names, so under the service
manager (a session's desktop started the browser) each starts with the
information level marker `<6>` (`Sys.OutputLevels`; the manager takes it
off and files the line as information, not as an error for a title
saying "Cannot"); `SayProblem` marks the few problems (a failed
navigation, a failed download, a crashed or hung process) as warnings.
In a terminal or a file the lines are plain.

**Downloads in the real browser**: `make browser-downloads-qemu-test`
(`scripts/qemu-browser-downloads.py`, not part of make test) serves
pages from the host and clicks coloured link bands found on the screen:
from a local page (file:, so the links are cross-site) an attachment, a
302 to one and an application/zip; then on the served page an
attachment, a redirect, an octet-stream and a `download` link. Each
download finishes under its name with the bytes served, the tab keeps
its page (title, location, the screen), no content process is started
for a cross-site download, Back skips no entry, and "Cannot display the
page" never appears. `make web-load-test`'s loading part checks the
same in libweb (a download from the initial about:blank, an attachment
after a redirect to another site, 204).

**Tests**: `make browser-test` (`tools/BrowserTest`: addresses and
keywords, the history's queries, bookmark folders, tags and both file
formats, the suggestions' matching and ranking, the session file and
closed tabs and windows, the search engines, the console log, source
colouring, passwords); `scripts/test-input.py`'s browser part shows a
local page (title, script, background), then checks the chrome: the
menu bar, toolbars, tabs and page in that order, Tools > Options...
changing a setting from the keyboard, the Library, the location bar's
suggestions and the find bar with Highlight all; then the process model
checks.

## Browser process model

A page that crashes or loops for ever takes only its own tabs with it:
the pages run in **content processes** (renderers), the browser's
windows, tabs and network in the **browser process**, as in the other
browsers.

```
browser process (/app/browser)                       content processes (/bin/webcontent)
+---------------------------------------------+       +-----------------------------------+
| GUI thread: windows, tabs, TWebView facades |       | page thread: TWebEngineView in a  |
|   paints frames from shared sections,       | chan- |   window-less control host:       |
|   sends input, shows dialogs and menus      | nels  |   parse, style, layout, paint,    |
| IPC thread (WebView.ContentIo): every       |<----->|   scripts (libweb, libjavascript) |
|   channel and process handle; pings, the    |       | no sockets, no files: it asks     |
|   network service, queue to the GUI         |       |   the browser (transport)         |
| network threads: one per HTTP exchange      |       | sandboxed (kernel restrictions)   |
+---------------------------------------------+       +-----------------------------------+
         ^ shared section per view: the frame (no pixels through the channel)
```

**Processes.** The browser process keeps the user interface (chrome,
tabs, the address bar), the network stack - libhttp's client and its
connections, the cookie jar, the HTTP cache, HSTS - local storage,
history, bookmarks and downloads: the single authority for anything
that touches the network or the disk. The network runs as a *service
in the browser process* (`WebView.NetworkService`) rather than a
network process of its own: the browser already owns the profile, the
client and cookie jar are thread safe, and the service runs on the IPC
thread and per-exchange threads, never on the GUI thread, so a busy
window does not hold loads up; a separate process would add a hop and
a process to watch for a robustness the browser gets anyway (a network
crash would end the browser either way while the UI and the network
share the profile). Splitting it out later needs only another endpoint
for the same messages.

Content processes are `/bin/webcontent` (`userland/system/webcontent/webcontent.pas`,
units in `userland/system/webcontent`), started by libwebview's process manager
(`WebView.ContentProcesses`) with its end of a channel passed as a
handle (`ProcessPassHandles`) and its options on the command line
(`--channel`, `--site`, `--scale`, `--script-limit`, `--memory-limit`,
`--theme`, `--sandbox`). **Process per site:** a site is a scheme and a
registrable domain (`WebView.Sites`, libhttp's public suffix rules:
`https://www.example.com` and `https://mail.example.com` are one site),
an IP address or a host without one its own; all local files are the
site `file:`, the browser's pages `about:`; about:blank, data: and
javascript: take their opener's. Views of one site share a process up
to `MaximumViewsPerProcess` (4), two sites never; at most 30 processes
(two of the IPC thread's 64 wait handles each), past that a view runs
its page in the browser. A process without views is asked to end
(`IpcShutdown`); one that has not ended `ShutdownGraceMilliseconds`
(3 s) later - a script or a storm of tasks keeps its page thread busy,
or it is swapping - is ended by force from the ping timer, so closing a
tab gives back its memory and processor even then (the browser never
waits for it).

**Navigation across sites.** The engine asks its host before every
top-level navigation and again when a redirect ended on another URL
(`TNavigableObserver.NavigationAllowed`, libweb). In a content process a
navigation to another site than the process's is not started: it goes
to the browser (`IpcOpenUrl`, with a form's method and body), and the
view moves to a process of that site (`TWebView.NavigateRemote`) once
the navigation has a document. Until then the page shown stays in its
process - on the screen, in the history and the location bar, its
loading state told as requesting - while a *provisional* view of the
new site's process fetches the response
(`WebView.Control.Provisional.inc`; Firefox's order, and the HTML
Standard's, where a document is replaced only by a document). What the
provisional view says (surface, frames, loading states) waits; at its
first location change or a network error (whose error page is a
document) it commits: the old site's entries become back entries, the
old view is destroyed, what waited is handled in order, and the process
is told as started. A response that is no document - an attachment, a
type the engine cannot show, 204, 205 - is handed over as a download
(the provisional view sends `IpcDownloadRequested` first) and ends the
navigation (`IpcNavigationAborted`, libweb's
`TNavigableObserver.NavigationAborted`): the provisional view is closed
and the page shown never left, with its scroll position and process.
Another navigation, Stop, a step in the history, Reload and the new
process's end drop it the same way. (Before, the view moved at once,
and a cross-site link that downloaded - vimm.net's links to a download
site's dl.php - left the tab on "Cannot display the page" in a new
process.) libweb itself never makes a page for a download: a navigable
still at its initial about:blank stays there. Back and forward within a site are
the process's session history; across sites the view keeps the URLs it
left (`FBackUrls`, `FForwardUrls`) and loads them again (no page state
kept, unlike a back-forward cache).

**Cross-site iframes stay in their embedder's process** in this pass:
a frame of another site is laid out, painted and scripted by the
embedding page's renderer, which therefore may hold another site's
documents. The network service gives such a frame its site's cookies
in the embedder's partition only (state partitioning, as Firefox's Total
Cookie Protection): what the frame's responses and document.cookie set
is kept under the process's site, and the frame never sees its site's
own cookies (storage is still refused by the lock).
Out-of-process iframes are the next step: libweb lays a remote frame out
as an empty replaced box and reports its rectangle; the frame gets a
view of its own in its site's process (`IpcCreateView` with a parent
view and a frame token), whose frames the browser composites into the
parent's at that rectangle, clipped by its ancestors' clips; input is
routed by the browser's hit test of the frame rectangles (the frame's
process gets pointer events in its coordinates, the focused frame the
keys); `postMessage`, `window.parent`, `frames[]` and `location` across
processes go through proxies forwarding to the other renderer through
the browser, and frame navigation of a remote frame is a browser
message.

**The protocol** (libwebipc, `userland/lib/webipc`, `libwebipc.so`,
units `WebIpc.*`, depends on libsystem and libdrawing). A message has a
kind, a view id (0: the process), a request id (0 for an event; a reply
has the kind `IpcReply` and the request's id) and a payload in the wire
format (`WebIpc.Wire`: little-endian fixed-width integers, doubles,
length-prefixed UTF-8 strings and byte arrays; a reader never reads
past its data, and a payload that does not parse raises `EIpcMalformed`,
which breaks the channel: a renderer sending garbage is not trusted).
Kinds (`WebIpc.Messages`, protocol version 4): 1-99 either way (hello,
ping, pong, reply, shutdown), 100-199 browser to renderer (create and
destroy a view, navigate, load HTML, back, forward, reload, stop,
resize with the scale and DPI, visible, focus, zoom, input, find,
select all, copy, clear selection, scroll, frame acknowledgements, menu
answers, scripting, view commands; version 2: 123 go to a history
offset, 124 restore a history, 125 the find highlight, 126 Page Info
(a request), 127 display options), 200-299 renderer to browser
(surface, frame, title, location, loading state, favicon, status text,
history state, zoom, cursor, link, download, navigation failure,
context menu, pop-up menu, console, script dialog, beforeunload,
clipboard write and read, selection, open URL, script interrupted,
input handled, unhandled key, page text; version 2: 226 a pop-up
blocked; 230 a fullscreen request and 231 a pointer lock request from
the page, answered by 130 the browser leaving or refusing fullscreen
and 131 the pointer lock's state; input kind 10, a locked pointer's
motion), 300-399 the network service
(hop start, cancel, head, data, done; local file; cookie get and set;
storage load, set, remove, clear; about pages; 340-342 the storage
service: an IndexedDB request, a client closed, and a notice the other
way; 343-344 the per-origin records of service worker registrations;
350-358 WebSockets: open, send, close, abort from the renderer,
opened, message, bytes sent, close received, closed from the browser).
Version 7 added printing: 135 print to PDF (a request with
`TIpcPrintRequest`, the print settings; the reply `TIpcPrintResult`,
the page count and the PDF's bytes) and 234 the page called
`window.print()` (no payload). Version 8 added drag and drop and
composition: 152 a drag over the view, leaving it or dropped on it
(`TIpcDragEvent`: kind, point, text, address, files as a form picker
answer's encoding), 153 composed text (`TIpcComposition`: update,
commit, cancel), and 235 the page started a drag (its text and
address).
Records with encoders
and decoders for the larger payloads are in `WebIpc.ViewMessages` and
`WebIpc.NetworkMessages`. Version 2 changed three payloads: the history
state is a `TIpcHistoryState` (can go back and forward, the entries'
URLs and titles, the current index; also what `IpcRestoreHistory`
carries; at most 1000 entries, the index checked against them), find
asks with a `TIpcFindRequest` and is answered with a `TIpcFindResult`
(found, wrapped, the match count, -1 unknown), and the context menu's
`TIpcContextInfo` has the background image, editable, frame URL and
can-copy fields; new are `TIpcDisplayOptions` (images, text-only zoom,
author styles, pop-ups blocked, the encoding label, at most 64 bytes)
and `TIpcPageInfo` (seven texts, the meta and media lists, the form and
link counts). A view sends its display options right after it is made. A channel message holds at most 16 KiB, so a
protocol message goes in pieces with a 16-byte header each
(`WebIpc.Fragments`: kind, first/last flags, view, request, the whole
length; handles with the first piece; at most 256 MiB, the payload
growing with the pieces that come rather than allocated to the length
the first claims; the handles of a message cut off are closed). An endpoint
(`WebIpc.Endpoints`) never waits to send: what the channel refuses
(the other side has 64 messages queued) is kept, in order, and sent by
`Flush`, which the browser's IPC thread and the renderer's loop call
every few milliseconds while something waits; sending is thread safe,
handles given to `Send` are closed once the kernel took its own
reference. `tools/WebIpcTest` (`make web-ipc-test`) checks the wire
format both ways and against short and lying input, pieces around the
piece size and pieces that do not fit together, and every payload.

**Frames.** A content process paints each view into a section shared
with the browser (`WebIpc.SharedSurfaces`: `CreateSection`,
`MapSection`; the handle travels once with `IpcSurfaceCreated`, a new
one with every new size). After each turn of its loop a view with
something invalidated, whose last frame the browser has taken, paints
the damaged rectangle (the engine and its scroll bars, `PaintAll`
through a canvas clipped to it) and sends `IpcFramePresented`: the
frame number, the damage, the viewport's scroll position and the
document's size in device pixels, whether fixed boxes are on it, and
how far it got with input. The browser copies the damage into the
view's own picture on its GUI thread and acknowledges (`IpcFrameAck`);
only then may the next frame be painted, so the two never touch the
same pixels at once and a slow browser slows the renderer, not the
other way round. The browser always has a whole last frame to show.

**Threads and never waiting.** The browser's GUI thread never waits for
a renderer: everything it sends is queued if need be, every answer it
needs comes later (find: `OnFindResult`; selected text, page text: the
last told). The IPC thread (`WebView.ContentIo`) waits on every
channel and process handle; it notes pongs, answers the network
service's requests on the spot, and queues everything for a view to the
GUI thread, woken by one posted message however much waits. A renderer
may wait for the browser (`TContentConnection.Call`: an alert's answer,
the clipboard, a cookie, a local file, an about page); while it does
it answers pings and puts other messages aside. In the content process
the page thread runs scripts, layout and painting; image decoding and
other workers stay on their threads; it has no network threads of its
own (the network service has them).

**Async scrolling.** The browser's side of a renderer's frames is
`WebView.RemoteFrames` (the surface, the view's copy of the last frame
and its shift), apart from the control: it refuses frames of a replaced
surface or larger than theirs, clips damage and viewports to the frame
and keeps the renderer's scroll and document sizes within bounds before
using them; `tools/WebIpcTest` (`WebIpcTest.Frames`) plays a renderer
that replaces its surface while the browser scrolls and paints, and
checks that a replaced section is never read. Input carries a sequence number; frames and
`IpcInputHandled` say how far the renderer got. When input has gone
unanswered for 120 ms (a long layout, a busy script, a hung page), the
wheel moves the last frame in the browser itself, within the document's
size the last frame gave, and paints the page's background (the canvas
colour each frame carries, white when it is not opaque) where nothing
is known yet, as Firefox's APZ shows the background where it
checkerboards. Most of the time something is known: the content process
puts the display port its backing paints (half the view's height above
and below the viewport, without the fixed boxes) and the fixed boxes'
layer below the view's picture in the shared surface, and each frame
says which port rows changed (`PortTop`, `PortRows`, `PortMargin`,
`PortDamageTop`/`Bottom`, `FixedTop`, `FixedChanged` in the frame
info, protocol version 5); moved, the browser shows the port's rows and
draws the fixed layer over them where it was, so the page appears
where the wheel takes it and fixed headers stay. A port or layer that
does not fit its surface is ignored. Selections, the caret and inner
scroll bars are drawn on the picture only and miss from a moved port
until the renderer's frame. The browser keeps where the wheel took the page (an
offset in device pixels, not a running shift): a frame that handled
only some of the steps queued meanwhile is shown moved by the steps it
still lacks, never by all of them again (the page over-scrolled and
white strips opened, the gaps seen scrolling Amazon fast while it
loaded), and the shift ends with the frame that handled the last wheel
input (the shift is tied to the input about to be sent, not the one
before). A renderer that handled input but drew nothing still sends a
frame with no damage, so the browser learns where the page is. The
scroll bars stay where they were meanwhile.

**Input and the rest of the UI.** The facade sends pointer events (with
the held modifiers; `SetHeldModifiers` in libwindowing lets the content
process answer `HeldModifiers` as a window would), the wheel, keys and
context menu requests; the content host (`WebContent.Host`, a
`TControlHost` without a window) gives them to the engine and its scroll
bars as a window does (the pressed control keeps the pointer, hover
enter and leave). The pointer shape comes back (`IpcCursorChanged`).
The window's accelerators run before a view gets a key, so the
browser's shortcuts work whatever the page does. Pop-up menus (a
select's options) are described to the browser and shown there
(`IpcPopupMenu`, the answer `IpcMenuChosen`), and so are form pickers
(`IpcFormPicker`, `IpcFormPickerAnswer`; files dropped on the view go as
`IpcDropFiles`); context menus go to the
host's `OnContextMenuRequested`, else the facade's own menu. The
clipboard is the browser's. A page's alert, confirm, prompt and
beforeunload go to the host's handlers if it set them, else to a sheet
across the top of that view (`WebView.PromptSheet`), modal for that tab
only: the renderer waits, the browser and its other tabs go on.

**Crashes and hangs.** A content process that ends without being asked
(a crash, killed for memory, `about:crash`) is seen by the IPC thread
when its channel breaks or its process handle signals; its exit status
comes with the end. The IPC thread only stops watching it: freeing its
network service part (which waits for its fetch threads, and a lookup,
connect or TLS handshake runs to its timeout) and reaping the process
happen on a thread of its own (`WebView.ContentTeardown`), which then
delivers the end, so a crashed tab does not hold up the others'
messages; at browser exit a teardown still running is left to the
system. Each of its views shows "This tab crashed" with the
reason and Reload (`WebView.RecoveryPanels`), which loads the page again
in a new process; other tabs are not touched. The manager pings every
process once a second; one that has not answered for
`HangTimeoutMilliseconds` (setting `Browser/HangTimeout`, 8 s) shows a
bar in its views, "This page is not responding", with Wait (asked again
after another timeout) and Stop page (ends the process: the crashed
page). The slow script watchdog ending scripts three times within a
minute (`IpcScriptInterrupted`) shows the same bar. The browser prints
`process started PID`, `crashed STATUS`, `hung`, `responsive`, `wait`,
`stop` and `script-interrupted N` lines with the tab.

A content process answers pings in its loop, in `Call`, and also
between the steps of the engine's own long work (`Web.LongWork`): when
a window's realm is made the platform scripts run (a fraction of a second under
KVM, 3.4 s under TCG and more on a busy host, the longest single
script about 0.9 s there), and after each one `NoteLongWorkStep` lets
the process answer the pings that came (`AnswerWaitingPings`, at most
every 100 ms; other messages are put aside for the loop, which then
does not wait). Without that a renderer starting up under emulation
went 5 s or more without an answer and was taken for hung. Page
scripts never take such a step, so a looping script still goes
unanswered.

**The sandbox.** Before it runs any page a content process restricts
itself (`WebContent.Sandbox`) with a new kernel facility, **process
restrictions**: `CallSetProcessLimit(ProcessLimitRestrictions, Flags)`
(limit 6) adds `Restrict*` flags to the caller, which are never taken
away - not even by root - and are inherited by every process it starts
(`Processes.Restrictions`; libsystem's `Sys.Restrictions`:
`RestrictThisProcess`, `ThisProcessRestrictions`,
`LimitCommittedMemory`). `RestrictNetwork` refuses sockets,
`RestrictFileWrites` opening for writing, creating, truncating,
removing, renaming, linking, making directories and FIFOs and changing
attributes (also through the VFS access hook, so root too),
`RestrictFileReads` opening or looking at any path outside `/lib` and
`/etc` (libraries, fonts, the system's settings) and any device but
`/dev/null`, `/dev/random` and `/dev/urandom`, `RestrictProcessCreation`
starting programs, `RestrictPortConnections` making or connecting to
named ports (the display server, services), `RestrictProcessControl`
ending, stopping or asking any other process to end. Refusals are
`ErrorAccessDenied`. Handles it already holds (its channel, standard
output) keep working. A renderer also lowers the memory it may commit
(`--memory-limit`: a quarter of the machine's RAM, between 256 MiB and
2 GiB, `WebView.ContentMemory`; only root could raise it again), gives
five eighths of it to its pages' script heaps (`ContextHeapLimit`,
below), and sets its out-of-memory adjustment to 700 while none of its views is shown and
300 while one is, so a background renderer is ended before the browser
(0) when memory runs out (the kernel adds 150 more for being
sandboxed). The browser's setting `Browser/Sandbox` turns the
restrictions off for debugging.

**Pages cannot take the machine.** The YouTube report (one page slowing
the whole system to a crawl, then memory running out) is answered at
three levels:

- *Processor.* A renderer is in the Normal priority class while one of
  its views is shown, like the browser's window, and Background while
  none is (`WebContent.Sandbox`, see "Priority classes"); it starts as
  shown (Idle at its start made a renderer under TCG miss the pings
  of the hang check while its window's scripts were made). The desktop
  and task manager (Interactive) and the display server (System) stay
  above it, and fair share keeps a renderer with many busy threads from
  crowding out other programs at its level.
- *Memory.* Every content process is put in one job
  (`WebView.ContentMemory.PutInContentJob`, `Sys.Jobs`) whose commit
  limit is three fifths of RAM, next to each process's own limit; the
  system's commit limit and reserves protect the rest. A page that keeps
  allocating has its allocations refused (run time error 203) or its
  process ended for memory (137); the tab's crash panel then says the
  page ran out of memory (`EndedForMemory`: 203, or 137 when the
  kernel's last process ended for memory is that one), the other tabs
  live on. about:support shows both limits and the job's charge. With
  SysUtils a refused block is an `EOutOfMemory`, and one nothing caught
  ended the process with 217 (an unhandled exception: "crashed (status
  217)", what an Amazon product page did on a 2 GiB machine, whose pages
  get 510 MiB) and the runtime's report, which formats the message,
  allocated and was cut off. `WebContent.Crashes` replaces that report
  on every thread with one written from short strings (class, address,
  back trace with modules for `scripts/symbolize.py`) and ends an
  `EOutOfMemory` with 203; the content process's message loop passes
  one on instead of logging it and going on, and its main loop reports
  it before its finally blocks free (and allocate).
- *Hangs.* A page that stops answering gets the hang bar (Wait, Stop);
  a browser window that stops answering is ended from its close button
  (see "Programs that stop responding").

**WebSockets in the browser.** A page's WebSocket is the network
service's connection (`WebView.NetworkSockets`): the renderer decides
what its page may open (mixed content, CSP connect-src) and sends
`IpcWebSocketOpen` with its own number for it; the browser opens only
ws: and wss: URLs, upgrades a host HSTS knows to wss:, sends the page's
Origin only if it is of the process's site (else refuses), decides the
handshake's SameSite context from the site, and holds at most 200 per
process. Events come back from the connection's threads as messages
the renderer's loop hands to the page's channels; ended connections
are freed by the IPC thread's reaping, dropped ones on threads of
their own.

**What the browser refuses a renderer.** The network service knows the
site each process is locked to and does not take a renderer's word for
anything: local storage and IndexedDB only of URLs and origins of that
site (others are refused and logged, `[network] refused ...`); cookies,
for requests and document.cookie alike, under `Http.Cookies`'
`SiteLockedCookieContext`: everything is partitioned under the
process's site (a top-level navigation away is under its own site), and
a request is same-site only if the renderer says so and its URL is of
that site, so a process only ever gets its own site's cookies and the
cookies its frames' sites keep in its partition. (A renderer could
still claim a cross-site request is a top-level navigation and have Lax
cookies of another site sent with it, though never shown to it.)
local files only to the `file:` process, the browser's about pages only
to the `about:` process, only http and https exchanges. HSTS is the
browser's (an http:// request to a known host gets a 307 to https:// as
an internal redirect; Strict-Transport-Security is learned from every
response). CORS, mixed content, CSP and the referrer stay the
renderer's decisions about what its own page may see. Storage written
by a renderer is saved by the browser every 5 s.

**libwebview's API.** `TWebView` (`WebView.Control`) kept its public
API; the page engine that was the control is now `TWebEngineView`
(`WebView.Engine`, its parts in `WebView.Engine.*.inc`), which a content
process hosts and a view may host itself: `ProcessModel :=
ProcessModelInProcess` (or `DefaultWebViewProcessModel`, the browser's
`Browser/SeparateProcesses`) runs the engine in the program as a child
control, as before; it is also what a view falls back to when
`/bin/webcontent` is missing or no process can be started. `Page`,
`Navigable`, `Document` and `DocumentLayout` reach the engine only then
(nil otherwise); the browser sets its about pages with the new
`AboutPageProvider`. New: `OnFindResult`, `OnScriptDialog`,
`OnProcessEvent`, `ContentProcessId`, `TerminateContentProcess`,
`CrashContentProcess`, `HangContentProcess`; for the Firefox 3.6 style
chrome (see "Web view (libwebview)"): `HistoryEntries`, `HistoryIndex`,
`GoToHistoryOffset`, `RestoreHistory`, `OnFindDetails`,
`SetFindHighlight`, `RequestPageInfo`, `OnPageInfo`, `ImagesEnabled`,
`TextOnlyZoom`, `AuthorStylesEnabled`, `EncodingOverride`,
`SupportedEncodings`, `PopupsBlocked`, `OnPopupBlocked`, the new
`TWebContextInfo` fields, and the network's private browsing, offline,
cache, cookie, storage, HSTS and TLS functions in `WebView.Network` (the
network service takes the local storage lock of `WebView.Network`,
`EnterLocalStorage`, so the GUI thread can clear or switch it). The
engine gained hooks for
a host that is not its window: `OnPopupMenu`, `OnReadClipboard`,
`OnWriteClipboard`, `OnSelectionChanged`, `OnNavigationRequest`,
`NetworkContext`, `LocalStorage`, `NavigateWith`, `GetScrollState`.
libweb gained the transport (`Web.Fetch.Transports`:
`TNetworkTransport`, `THopResultSink`; `TNetworkContext.CreateForTransport`,
`DocumentCookie`, `SetDocumentCookie`; `THopRunner` sends through it),
local files read through it (`TFetcher.StartRemoteLocalFile`) and a
storage backend (`TWebStorageBackend`, `TWebStorageArea.LoadPair`).

**Tests.** `make web-ipc-test` (the protocol, on the host; version 2's
payloads both ways and refused when cut short at every length or when
their counts or indexes lie, `WebIpcTest.PagePayloads`); `make
web-load-test`'s browser features (`WebLoadTest.BrowserFeatures`: Page
Info of a served page, find's counts and wrapping, text-only zoom, No
Style, the encoding override, session restore and two back at once,
window.open reaching the host); `make http-test` (cookie policies and
their exceptions, removing a cookie, the cache's limit, offline);
`make tls-test` (certificate summaries); `make web-test` (the
selectable encodings);
`restricttest` (a coretest line: every restriction, inheritance, never
lifted); `scripts/test-input.py`'s browser part: two local pages share
one renderer and a page served from the test (another site) gets its
own (two webcontent processes), the served page loops with the
watchdog off and gets the "not responding" bar, Stop ends its renderer
(the tab shows it crashed), about:crash crashes the local renderer
(both its tabs show it), Reload brings the page back in a new process
and the browser lives on; no renderer starting up (the first page's,
the local pages', the one Reload starts) is ever reported hung.

**Not yet.** Out-of-process iframes (above); a network process; an
input method (the composition messages are there, no system IME calls
them); the selection's text in a context menu before the
renderer told it; per-page attribution of watchdog interrupts (all views
of the process hear them); cross-process `storage` events; dragging the
scroll bars while the renderer is hung; GPU compositing (frames are
CPU copies of the damage).
