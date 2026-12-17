// The members the platform scripts wrote, given the shape WebIDL gives
// (WebIDL 3.7): run last, once every interface is in place, over the
// interface objects, their prototypes and the window's own members as
// the scripts left them (natives.existingKeys: an engine interface's
// members not made yet are its own and already right).
//
// - Operations and accessor functions are not constructors and have no
//   prototype property (natives.makeOperation; a function expression
//   would be both).
// - An accessor's getter is named "get <name>" with length 0, its
//   setter "set <name>" with length 1; an operation is named after its
//   member and has the length WebIDL gives (98-operation-lengths.js: the
//   shortest overload's arguments before the first optional one), and an
//   interface object its constructor's length (0 without one).
// - Operations and attributes are enumerable; constants are read-only,
//   enumerable and not configurable.
(function (natives, global, internal) {
  "use strict";
  const existingKeys = natives.existingKeys;
  const makeOperation = natives.makeOperation;
  const getDescriptor = Object.getOwnPropertyDescriptor;
  const defineProperty = Object.defineProperty;
  const lengths = internal.operationLengths || {};
  const iteratorNames = ["keys", "values", "entries"];
  const constantName = /^[A-Z][A-Z0-9_]*$/;
  // ECMAScript's constructors are not WebIDL interfaces (some of their
  // members are written in JavaScript too, and are as ECMAScript wants).
  const languageNames = new Set(["Object", "Function", "Array", "Number", "Boolean", "String", "Symbol", "Date",
    "RegExp", "Error", "EvalError", "RangeError", "ReferenceError", "SyntaxError", "TypeError", "URIError",
    "AggregateError", "SuppressedError", "Map", "Set", "WeakMap", "WeakSet", "WeakRef", "FinalizationRegistry",
    "Promise", "Proxy", "ArrayBuffer", "SharedArrayBuffer", "DataView", "BigInt", "Iterator", "AsyncIterator",
    "DisposableStack", "AsyncDisposableStack", "Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array",
    "Uint16Array", "Int32Array", "Uint32Array", "Float16Array", "Float32Array", "Float64Array", "BigInt64Array",
    "BigUint64Array", "JSON", "Math", "Reflect", "Atomics", "Intl", "Temporal", "ShadowRealm"]);

  function memberName(key) {
    return typeof key === "symbol" ? "[" + key.description + "]" : key;
  }
  function setName(fn, name) {
    if (fn.name !== name) defineProperty(fn, "name", { value: name, configurable: true });
  }
  function setLength(fn, length) {
    if (length !== undefined && fn.length !== length)
      defineProperty(fn, "length", { value: length, configurable: true });
  }

  function shapeOperation(fn, key, table) {
    if (!makeOperation(fn)) return false;
    // keys, values and entries may share one function (an iterable's).
    if (!(iteratorNames.indexOf(key) >= 0 && iteratorNames.indexOf(fn.name) >= 0) &&
        typeof key === "string") setName(fn, key);
    if (table !== undefined && typeof key === "string" && Object.prototype.hasOwnProperty.call(table, key))
      setLength(fn, table[key]);
    // An iterable, maplike or setlike declaration's (WebIDL 3.7.9).
    else if (key === "forEach") setLength(fn, 1);
    else if (iteratorNames.indexOf(key) >= 0) setLength(fn, 0);
    return true;
  }

  function shapeAccessor(descriptor, key) {
    const name = memberName(key);
    let written = false;
    if (typeof descriptor.get === "function" && makeOperation(descriptor.get)) {
      setName(descriptor.get, "get " + name);
      setLength(descriptor.get, 0);
      written = true;
    }
    if (typeof descriptor.set === "function" && makeOperation(descriptor.set)) {
      setName(descriptor.set, "set " + name);
      setLength(descriptor.set, 1);
      written = true;
    }
    return written;
  }

  // The members of an interface prototype, an interface object (its
  // statics and constants) or the window.
  function shapeMembers(target, table, isWindow) {
    for (const key of existingKeys(target)) {
      if (key === "constructor" || key === "prototype" || key === "length" || key === "name") continue;
      const descriptor = getDescriptor(target, key);
      if (descriptor === undefined || !descriptor.configurable) continue;
      if (descriptor.get !== undefined || descriptor.set !== undefined) {
        if (shapeAccessor(descriptor, key) && typeof key === "string" && !descriptor.enumerable) {
          descriptor.enumerable = true;
          defineProperty(target, key, descriptor);
        }
        continue;
      }
      const value = descriptor.value;
      if (typeof value === "function") {
        // Interface objects (the window's, or one kept on another
        // interface) are not operations.
        if (typeof key === "string" && /^[A-Z]/.test(key)) continue;
        if (shapeOperation(value, key, table) && typeof key === "string" && !descriptor.enumerable) {
          descriptor.enumerable = true;
          defineProperty(target, key, descriptor);
        }
      } else if (!isWindow && typeof value === "number" && typeof key === "string" && constantName.test(key)) {
        defineProperty(target, key, { value: value, writable: false, enumerable: true, configurable: false });
      }
    }
  }

  for (const key of existingKeys(global)) {
    if (typeof key !== "string" || !/^[A-Z]/.test(key) || languageNames.has(key)) continue;
    const descriptor = getDescriptor(global, key);
    if (descriptor === undefined) continue;
    // A namespace (CSS, WebAssembly): its operations.
    if (descriptor.value !== null && typeof descriptor.value === "object" && lengths[key] !== undefined) {
      shapeMembers(descriptor.value, lengths[key], false);
      continue;
    }
    if (typeof descriptor.value !== "function") continue;
    const Interface = descriptor.value;
    const prototypeDescriptor = getDescriptor(Interface, "prototype");
    if (prototypeDescriptor === undefined || prototypeDescriptor.value === null ||
        typeof prototypeDescriptor.value !== "object") continue;
    const table = lengths[key];
    if (natives.isScriptFunction(Interface)) {
      if (table !== undefined) setLength(Interface, table[""]);
      if (Interface.name === "Class") setName(Interface, key);
    }
    shapeMembers(Interface, table === undefined ? undefined : table.static, false);
    shapeMembers(prototypeDescriptor.value, table, false);
  }
  shapeMembers(global, lengths.window, true);
})
