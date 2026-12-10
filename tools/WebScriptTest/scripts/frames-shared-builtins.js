// Every realm runs the platform scripts' code compiled once for the
// runtime (Js.SharedScripts). The realms stay apart: what one realm's
// platform code makes is that realm's, changing one realm's built-ins
// leaves the others alone, and caches filled by one realm are not used
// for another's objects.

function makeFrame() {
  var frame = document.createElement("iframe");
  document.body.appendChild(frame);
  return frame.contentWindow;
}

// The parent's platform code runs first and fills its caches.
var headers = new Headers([["a", "1"]]);
headers.append("b", "2");
try { new Headers([["bad name", "x"]]); } catch (error) { }

var first = makeFrame();
var second = makeFrame();

// Errors and objects made by a frame's platform code are the frame's.
var thrown = null;
try { new first.Headers([["bad name", "x"]]); } catch (error) { thrown = error; }
check("a frame's platform error is its own TypeError", thrown instanceof first.TypeError);
check("not the parent's TypeError", !(thrown instanceof TypeError));
var made = new first.Headers([["a", "1"]]);
check("a frame's platform object has its prototype", Object.getPrototypeOf(made) === first.Headers.prototype);
check("its entries are the frame's arrays", Array.from(made)[0] instanceof first.Array);
check("the prototypes differ by realm", first.Headers.prototype !== Headers.prototype &&
  first.Headers.prototype !== second.Headers.prototype);

// Changing one realm's built-ins changes only that realm.
first.Headers.prototype.append = function () { return "patched"; };
check("a patched frame built-in is used there", new first.Headers().append("c", "3") === "patched");
var plain = new Headers();
plain.append("c", "3");
check("the parent's built-in is untouched", plain.get("c") === "3");
var other = new second.Headers();
other.append("c", "3");
check("another frame's built-in is untouched", other.get("c") === "3");
first.Array.prototype.push = function () { throw new Error("patched push"); };
check("the parent's Array is untouched", [1].concat([2]).length === 2 && (function () {
  var list = []; list.push(1); return list.length === 1;
})());

// A global binding cached by the parent's run is not used for a frame:
// each realm's platform code reads its own globals.
first.eval("var seen = 0; Object.defineProperty(Object.prototype, 'sharedProbe', " +
  "{ set: function (value) { seen++; }, configurable: true });");
var target = {};
target.sharedProbe = 1;
check("the parent's objects take no frame setter", target.sharedProbe === 1 && first.seen === 0);
var fromFrame = first.eval("var object = {}; object.sharedProbe = 1; object");
check("the frame's objects take its setter", first.seen === 1 && !Object.prototype.hasOwnProperty.call(fromFrame, "sharedProbe"));

// Platform code that adds properties to fresh objects (filling its add
// caches in one realm) honours a setter another realm puts on its own
// Object.prototype.
var url = new URL("https://example.test/a?b=1");
url.searchParams.append("c", "2");
var frameUrl = new first.URL("https://example.test/a?b=1");
frameUrl.searchParams.append("c", "2");
check("URL objects work in both realms", url.search === "?b=1&c=2" && frameUrl.search === "?b=1&c=2");
first.eval("delete Object.prototype.sharedProbe");

// Many frames: each new realm adds little to the script heap now that the
// platform code is shared (measured: about 0.8 MB, was about 1.4 MB).
gc();
var before = scriptHeapBytes();
var frames = [];
for (var index = 0; index < 20; index++)
  frames.push(makeFrame());
gc();
var perFrame = (scriptHeapBytes() - before) / 20;
check("a frame realm stays under 1.1 MB of script heap (" + Math.round(perFrame / 1024) + " kB)", perFrame < 1100 * 1024);

// The frames go: the platform code's caches that named their objects do
// not keep their realms.
var iframes = document.querySelectorAll("iframe");
for (var index = 0; index < iframes.length; index++)
  iframes[index].remove();
first = second = made = other = thrown = fromFrame = frameUrl = null;
frames = []; iframes = null;
gc();
gc();
var after = scriptHeapBytes();
check("removed frames' realms are freed (" + Math.round((after - before) / 1024) + " kB kept)",
  after - before < 2 * 1024 * 1024);
