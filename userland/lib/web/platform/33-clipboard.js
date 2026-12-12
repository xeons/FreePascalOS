// The asynchronous Clipboard API (Clipboard API and events 6): the
// Clipboard (navigator.clipboard: readText, writeText, read, write) and
// ClipboardItem, over the system clipboard's text (the script
// environment's ReadClipboard and WriteClipboard; natives in
// Web.Script.NativeClipboard). Secure contexts only. As in Firefox,
// reading and writing need the window's transient user activation (a
// click or key press just before; not consumed), so a page cannot read
// or fill the clipboard on its own; query({ name: "clipboard-write" })
// answers "granted" and "clipboard-read" "prompt". The clipboard holds
// text: text/plain is read and written, other types are refused.
(function (natives, global, internal) {
  "use strict";
  if (!global.isSecureContext) return;
  const token = internal.token;
  const mandatoryTypes = ["text/plain", "text/html", "image/png"];
  internal.permissionStates["clipboard-write"] = "granted";

  // ---- ClipboardItem ----

  const itemData = new WeakMap();
  function itemState(object) {
    const state = itemData.get(object);
    if (state === undefined) throw new TypeError("Illegal invocation");
    return state;
  }

  class ClipboardItem {
    constructor(items, options) {
      if (items === null || typeof items !== "object")
        throw new TypeError("Failed to construct 'ClipboardItem': The provided value is not of type " +
          "'record<DOMString, (DOMString or Blob or Promise<(DOMString or Blob)>)>'.");
      const types = Object.keys(items);
      if (types.length === 0)
        throw new TypeError("Failed to construct 'ClipboardItem': Empty dictionary argument.");
      const init = options == null ? {} : options;
      const style = init.presentationStyle === undefined ? "unspecified" : String(init.presentationStyle);
      if (["unspecified", "inline", "attachment"].indexOf(style) < 0)
        throw new TypeError("Failed to construct 'ClipboardItem': The provided value '" + style + "' is not a " +
          "valid enum value of type PresentationStyle.");
      const entries = new Map();
      for (const type of types) entries.set(type, items[type]);
      itemData.set(this, { entries: entries, types: Object.freeze(types.slice()), style: style });
    }
    get types() { return itemState(this).types; }
    get presentationStyle() { return itemState(this).style; }
    getType(type) {
      let state;
      try {
        state = itemState(this);
      } catch (error) {
        return Promise.reject(error);
      }
      const name = String(type);
      if (!state.entries.has(name))
        return Promise.reject(internal.domException("The type '" + name + "' was not found.", "NotFoundError"));
      return Promise.resolve(state.entries.get(name)).then(function (value) {
        if (value instanceof Blob) return value;
        return new Blob([String(value)], { type: name });
      });
    }
    static supports(type) {
      return mandatoryTypes.indexOf(String(type)) >= 0;
    }
  }
  internal.finishInterface(ClipboardItem, "ClipboardItem");

  // ---- Clipboard ----

  function refuseWithoutActivation(what) {
    if (internal.hasTransientActivation()) return null;
    return Promise.reject(internal.domException(what + " needs the user to interact with the page first.",
      "NotAllowedError"));
  }

  function readText() {
    const text = natives.clipboardRead();
    if (text === null)
      return Promise.reject(internal.domException("There is no clipboard to read.", "NotAllowedError"));
    return Promise.resolve(text);
  }

  function writeText(text) {
    if (!natives.clipboardWrite(text))
      return Promise.reject(internal.domException("There is no clipboard to write.", "NotAllowedError"));
    return Promise.resolve(undefined);
  }

  class Clipboard extends EventTarget {
    constructor(key) {
      if (key !== token) internal.illegal();
      super();
    }
    readText() {
      return refuseWithoutActivation("Reading the clipboard") || readText();
    }
    writeText(data) {
      if (arguments.length < 1)
        return Promise.reject(new TypeError("Failed to execute 'writeText' on 'Clipboard': 1 argument required."));
      const text = String(data);
      return refuseWithoutActivation("Writing the clipboard") || writeText(text);
    }
    read() {
      return refuseWithoutActivation("Reading the clipboard") || readText().then(function (text) {
        if (text === "") return [];
        return [new ClipboardItem({ "text/plain": new Blob([text], { type: "text/plain" }) })];
      });
    }
    write(data) {
      if (arguments.length < 1)
        return Promise.reject(new TypeError("Failed to execute 'write' on 'Clipboard': 1 argument required."));
      let items;
      try {
        items = Array.from(data);
        for (const item of items) itemState(item);
      } catch (error) {
        return Promise.reject(new TypeError("Failed to execute 'write' on 'Clipboard': The provided value " +
          "is not a sequence of ClipboardItem."));
      }
      const refused = refuseWithoutActivation("Writing the clipboard");
      if (refused !== null) return refused;
      if (items.length !== 1)
        return Promise.reject(internal.domException("One clipboard item may be written at a time.",
          "NotAllowedError"));
      const item = items[0];
      for (const type of item.types)
        if (mandatoryTypes.indexOf(type) < 0)
          return Promise.reject(internal.domException("The type '" + type + "' is not supported.",
            "NotAllowedError"));
      if (item.types.indexOf("text/plain") < 0)
        return Promise.reject(internal.domException("The clipboard takes text only.", "NotAllowedError"));
      return item.getType("text/plain").then(function (blob) { return blob.text(); }).then(writeText);
    }
  }
  internal.finishInterface(Clipboard, "Clipboard");

  let clipboard = null;
  const holder = { get clipboard() { if (clipboard === null) clipboard = new Clipboard(token); return clipboard; } };
  const descriptor = Object.getOwnPropertyDescriptor(holder, "clipboard");
  descriptor.enumerable = true;
  Object.defineProperty(global.Navigator.prototype, "clipboard", descriptor);
})
