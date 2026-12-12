// What pages may learn of the device (Web.DeviceInfo), in secure
// contexts only, as the specifications expose them:
//
// - Device Memory: navigator.deviceMemory, the memory in GiB rounded to
//   a power of two between 0.25 and 8.
// - The Keyboard API: navigator.keyboard, a Keyboard with getLayoutMap()
//   (Keyboard Map: a KeyboardLayoutMap from each writing system key's
//   code to what it types unshifted on the system's layout - us, uk, de
//   or fr, the layouts the system has - a dead key giving its accent),
//   and lock() and unlock() (Keyboard Lock: the codes are checked and
//   kept; the system's own keys are not taken from it, as the platform
//   gives pages no way to).
(function (natives, global, internal) {
  "use strict";
  if (!global.isSecureContext) return;
  const token = internal.token;
  const NavigatorPrototype = global.Navigator.prototype;

  function defineGetter(target, name, getter) {
    const holder = {};
    Object.defineProperty(holder, name, { get: getter, configurable: true, enumerable: true });
    const descriptor = Object.getOwnPropertyDescriptor(holder, name);
    Object.defineProperty(descriptor.get, "name", { value: "get " + name });
    Object.defineProperty(target, name, descriptor);
  }

  defineGetter(NavigatorPrototype, "deviceMemory", function () { return natives.deviceMemory(); });

  // ---- Keyboard Map ----

  // The writing system keys (UI Events code values) and what they type
  // on a US layout; the other layouts are the keys that differ.
  const usLayout = {
    Backquote: "`", Digit1: "1", Digit2: "2", Digit3: "3", Digit4: "4", Digit5: "5", Digit6: "6", Digit7: "7",
    Digit8: "8", Digit9: "9", Digit0: "0", Minus: "-", Equal: "=", KeyQ: "q", KeyW: "w", KeyE: "e", KeyR: "r",
    KeyT: "t", KeyY: "y", KeyU: "u", KeyI: "i", KeyO: "o", KeyP: "p", BracketLeft: "[", BracketRight: "]",
    KeyA: "a", KeyS: "s", KeyD: "d", KeyF: "f", KeyG: "g", KeyH: "h", KeyJ: "j", KeyK: "k", KeyL: "l",
    Semicolon: ";", Quote: "'", Backslash: "\\", KeyZ: "z", KeyX: "x", KeyC: "c", KeyV: "v", KeyB: "b",
    KeyN: "n", KeyM: "m", Comma: ",", Period: ".", Slash: "/"
  };
  const layoutChanges = {
    us: {},
    uk: { Backslash: "#", IntlBackslash: "\\" },
    de: { Minus: "\u00df", Equal: "\u00b4", KeyY: "z", BracketLeft: "\u00fc", BracketRight: "+",
      Semicolon: "\u00f6", Quote: "\u00e4", Backquote: "^", Backslash: "#", KeyZ: "y", Slash: "-",
      IntlBackslash: "<" },
    fr: { Digit1: "&", Digit2: "\u00e9", Digit3: "\"", Digit4: "'", Digit5: "(", Digit6: "-", Digit7: "\u00e8",
      Digit8: "_", Digit9: "\u00e7", Digit0: "\u00e0", Minus: ")", KeyQ: "a", KeyW: "z", BracketLeft: "^",
      BracketRight: "$", KeyA: "q", Semicolon: "m", Quote: "\u00f9", Backquote: "\u00b2", Backslash: "*",
      KeyZ: "w", KeyM: ",", Comma: ";", Period: ":", Slash: "!", IntlBackslash: "<" }
  };

  function layoutEntries() {
    const changes = layoutChanges[natives.keyboardLayout()] || layoutChanges.us;
    const entries = [];
    for (const code of Object.keys(usLayout)) entries.push([code, code in changes ? changes[code] : usLayout[code]]);
    for (const code of Object.keys(changes)) if (!(code in usLayout)) entries.push([code, changes[code]]);
    return entries;
  }

  const mapData = new WeakMap();
  function entriesOf(map) {
    const data = mapData.get(map);
    if (data === undefined) throw new TypeError("Illegal invocation");
    return data;
  }

  // A readonly maplike<DOMString, DOMString>.
  class KeyboardLayoutMap {
    constructor(key, entries) {
      if (key !== token) internal.illegal();
      mapData.set(this, new Map(entries));
    }
    get size() { return entriesOf(this).size; }
    entries() { return entriesOf(this).entries(); }
    keys() { return entriesOf(this).keys(); }
    values() { return entriesOf(this).values(); }
    get(key) { return entriesOf(this).get(String(key)); }
    has(key) { return entriesOf(this).has(String(key)); }
    forEach(callback, thisArg) {
      if (typeof callback !== "function") throw new TypeError("The callback is not a function");
      const map = this;
      entriesOf(this).forEach(function (value, key) { callback.call(thisArg, value, key, map); });
    }
  }
  Object.defineProperty(KeyboardLayoutMap.prototype, Symbol.iterator, {
    value: KeyboardLayoutMap.prototype.entries, writable: true, configurable: true });
  internal.finishInterface(KeyboardLayoutMap, "KeyboardLayoutMap");

  // ---- Keyboard Lock ----

  // UI Events' code values (the keys a lock may name).
  const codeValues = new Set(Object.keys(usLayout).concat([
    "IntlBackslash", "IntlRo", "IntlYen", "AltLeft", "AltRight", "CapsLock", "ContextMenu", "ControlLeft",
    "ControlRight", "Enter", "MetaLeft", "MetaRight", "ShiftLeft", "ShiftRight", "Space", "Tab", "Convert",
    "KanaMode", "Lang1", "Lang2", "Lang3", "Lang4", "Lang5", "NonConvert", "Delete", "End", "Help", "Home",
    "Insert", "PageDown", "PageUp", "ArrowDown", "ArrowLeft", "ArrowRight", "ArrowUp", "NumLock", "Numpad0",
    "Numpad1", "Numpad2", "Numpad3", "Numpad4", "Numpad5", "Numpad6", "Numpad7", "Numpad8", "Numpad9",
    "NumpadAdd", "NumpadBackspace", "NumpadClear", "NumpadClearEntry", "NumpadComma", "NumpadDecimal",
    "NumpadDivide", "NumpadEnter", "NumpadEqual", "NumpadHash", "NumpadMemoryAdd", "NumpadMemoryClear",
    "NumpadMemoryRecall", "NumpadMemoryStore", "NumpadMemorySubtract", "NumpadMultiply", "NumpadParenLeft",
    "NumpadParenRight", "NumpadStar", "NumpadSubtract", "Escape", "Fn", "FnLock", "PrintScreen", "ScrollLock",
    "Pause", "BrowserBack", "BrowserFavorites", "BrowserForward", "BrowserHome", "BrowserRefresh",
    "BrowserSearch", "BrowserStop", "Eject", "LaunchApp1", "LaunchApp2", "LaunchMail", "MediaPlayPause",
    "MediaSelect", "MediaStop", "MediaTrackNext", "MediaTrackPrevious", "Power", "Sleep", "AudioVolumeDown",
    "AudioVolumeMute", "AudioVolumeUp", "WakeUp", "Backspace"
  ]));
  for (let number = 1; number <= 24; number++) codeValues.add("F" + number);

  const keyboardData = new WeakMap();

  function isTopLevel() {
    try {
      return global.top === global;
    } catch (error) {
      return false;
    }
  }

  // Whether the window may read the layout: the top-level window and
  // frames of its origin (the "keyboard-map" policy's default).
  function mayReadLayout() {
    try {
      return global.top.location.origin === global.location.origin;
    } catch (error) {
      return false;
    }
  }

  class Keyboard extends EventTarget {
    constructor(key) {
      if (key !== token) internal.illegal();
      super();
      keyboardData.set(this, { locked: null });
    }
    getLayoutMap() {
      if (!keyboardData.has(this)) return Promise.reject(new TypeError("Illegal invocation"));
      if (!mayReadLayout())
        return Promise.reject(internal.domException("The keyboard layout may not be read in this frame.",
          "SecurityError"));
      return Promise.resolve(new KeyboardLayoutMap(token, layoutEntries()));
    }
    lock(keyCodes) {
      const data = keyboardData.get(this);
      if (data === undefined) return Promise.reject(new TypeError("Illegal invocation"));
      let codes = [];
      if (keyCodes !== undefined) {
        if (keyCodes === null || typeof keyCodes !== "object" || typeof keyCodes[Symbol.iterator] !== "function")
          return Promise.reject(new TypeError("Failed to execute 'lock' on 'Keyboard': The provided value " +
            "cannot be converted to a sequence."));
        codes = Array.from(keyCodes, String);
      }
      if (!isTopLevel())
        return Promise.reject(internal.domException("The keyboard can be locked only by the top-level " +
          "window.", "InvalidStateError"));
      for (const code of codes)
        if (!codeValues.has(code))
          return Promise.reject(internal.domException("'" + code + "' is not a key code.", "InvalidAccessError"));
      data.locked = new Set(codes);
      return Promise.resolve(undefined);
    }
    unlock() {
      const data = keyboardData.get(this);
      if (data === undefined) throw new TypeError("Illegal invocation");
      data.locked = null;
    }
  }
  internal.finishInterface(Keyboard, "Keyboard");
  internal.defineHandler(Keyboard.prototype, "layoutchange");

  let keyboard = null;
  defineGetter(NavigatorPrototype, "keyboard", function () {
    if (keyboard === null) keyboard = new Keyboard(token);
    return keyboard;
  });
})
