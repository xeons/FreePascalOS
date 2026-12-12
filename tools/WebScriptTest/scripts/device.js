// Device Memory and the Keyboard API (Keyboard Map, Keyboard Lock).
check("navigator.deviceMemory is a power of two between 0.25 and 8",
  typeof navigator.deviceMemory === "number" && navigator.deviceMemory >= 0.25 && navigator.deviceMemory <= 8 &&
  Math.log2(navigator.deviceMemory) === Math.round(Math.log2(navigator.deviceMemory)) &&
  Object.getOwnPropertyDescriptor(Navigator.prototype, "deviceMemory").get.name === "get deviceMemory");

var keyboard = navigator.keyboard;
check("navigator.keyboard is a Keyboard, an EventTarget, the same each time",
  keyboard instanceof Keyboard && keyboard instanceof EventTarget && navigator.keyboard === keyboard &&
  "onlayoutchange" in keyboard && typeof KeyboardLayoutMap === "function");
check("Keyboard cannot be constructed", (function () {
  try { new Keyboard(); return false; } catch (e) { return e instanceof TypeError; }
})());

var layoutMap = null;
keyboard.getLayoutMap().then(function (map) { layoutMap = map; });

var lockOutcome = null;
var badLockOutcome = null;
keyboard.lock(["KeyW", "KeyA", "Escape"]).then(function () { lockOutcome = "locked"; },
  function (e) { lockOutcome = e.name; });
keyboard.lock(["NotAKey"]).then(function () { badLockOutcome = "locked"; },
  function (e) { badLockOutcome = e.name; });
keyboard.unlock();

var frame = document.createElement("iframe");
document.body.appendChild(frame);
var frameLockOutcome = null;
frame.contentWindow.navigator.keyboard.lock([]).then(function () { frameLockOutcome = "locked"; },
  function (e) { frameLockOutcome = e.name; });

function after() {
  check("getLayoutMap gives a KeyboardLayoutMap of the US layout's writing keys",
    layoutMap instanceof KeyboardLayoutMap && layoutMap.get("KeyA") === "a" && layoutMap.get("Semicolon") === ";" &&
    layoutMap.get("Digit1") === "1" && layoutMap.has("Slash") && !layoutMap.has("Enter") &&
    layoutMap.get("Enter") === undefined && layoutMap.size === 47);
  var keys = [];
  for (var entry of layoutMap) keys.push(entry[0]);
  var counted = 0;
  layoutMap.forEach(function (value, key, map) { if (map === layoutMap && typeof value === "string") counted++; });
  check("the map iterates as a maplike", keys.length === 47 && keys.indexOf("KeyQ") >= 0 && counted === 47 &&
    Array.from(layoutMap.keys()).length === 47 && Array.from(layoutMap.values()).indexOf("z") >= 0);
  check("lock takes key codes and refuses others", lockOutcome === "locked" && badLockOutcome === "InvalidAccessError");
  check("a frame cannot lock the keyboard", frameLockOutcome === "InvalidStateError");
  frame.remove();
}
