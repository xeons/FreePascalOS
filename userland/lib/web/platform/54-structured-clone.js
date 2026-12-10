// structuredClone and the clone of window.postMessage and MessagePort
// within the heap (HTML Standard 2.7: StructuredSerializeWithTransfer and
// StructuredDeserializeWithTransfer in one walk). Copied: primitives,
// plain objects and arrays, Boolean, Number, String and BigInt objects,
// Date, RegExp, Map, Set, the native errors, ArrayBuffer (resizable ones
// too), typed arrays and DataView (views of one buffer share its copy),
// DOMException, Blob and File, with cycles and shared references; the
// serializable platform objects of later scripts come through
// internal.cloneHooks (ImageData, ImageBitmap: 76-canvas.js; modules:
// 57-webassembly.js). Anything else - a function, a symbol, a
// SharedArrayBuffer, a node, a MessagePort that is not transferred - is a
// DataCloneError.
//
// Transfer: the ArrayBuffers of the transfer list are detached after the
// clone (the copy has their bytes), and its MessagePorts become the ports
// the caller makes for the receiving side, also where the message itself
// refers to them (postMessage({ port: port2 }, "*", [port2])). Objects of
// another realm of the heap (a frame posting to its parent) are told
// apart by brand checks and their toStringTag rather than instanceof.
(function (natives, global, internal) {
  "use strict";
  const toStringOf = Object.prototype.toString;
  const hasOwn = Object.prototype.hasOwnProperty;
  const keysOf = Object.keys;
  const getPrototypeOf = Object.getPrototypeOf;
  const isArray = Array.isArray;
  const arrayFrom = Array.from;
  const isView = ArrayBuffer.isView;
  const iterator = Symbol.iterator;
  const NativeArrayBuffer = ArrayBuffer;
  const NativeUint8Array = Uint8Array;
  const NativeDataView = DataView;
  const NativeMap = Map;
  const NativeSet = Set;
  const NativeDate = Date;
  const NativeRegExp = RegExp;
  const getTime = Date.prototype.getTime;
  const mapForEach = Map.prototype.forEach;
  const setForEach = Set.prototype.forEach;
  const mapSet = Map.prototype.set;
  const setAdd = Set.prototype.add;

  function getterOf(prototype, name) {
    const descriptor = Object.getOwnPropertyDescriptor(prototype, name);
    return descriptor === undefined ? undefined : descriptor.get;
  }
  const bufferByteLength = getterOf(ArrayBuffer.prototype, "byteLength");
  const bufferResizable = getterOf(ArrayBuffer.prototype, "resizable");
  const bufferMaxByteLength = getterOf(ArrayBuffer.prototype, "maxByteLength");
  const bufferDetached = getterOf(ArrayBuffer.prototype, "detached");
  const bufferTransfer = ArrayBuffer.prototype.transfer;
  const typedArrayPrototype = getPrototypeOf(Int8Array.prototype);
  const typedArrayTag = getterOf(typedArrayPrototype, Symbol.toStringTag);
  const typedArrayBuffer = getterOf(typedArrayPrototype, "buffer");
  const typedArrayOffset = getterOf(typedArrayPrototype, "byteOffset");
  const typedArrayLength = getterOf(typedArrayPrototype, "length");
  const typedArraySet = typedArrayPrototype.set;
  const viewBuffer = getterOf(DataView.prototype, "buffer");
  const viewOffset = getterOf(DataView.prototype, "byteOffset");
  const viewByteLength = getterOf(DataView.prototype, "byteLength");
  const sourceOf = getterOf(RegExp.prototype, "source");
  const flagsOf = getterOf(RegExp.prototype, "flags");

  const typedArrays = { Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array,
    Float32Array, Float64Array, BigInt64Array, BigUint64Array };
  if (typeof Float16Array === "function") typedArrays.Float16Array = Float16Array;
  const errorConstructors = { Error, EvalError, RangeError, ReferenceError, SyntaxError, TypeError, URIError };
  const DOMExceptionClass = typeof DOMException === "function" ? DOMException : undefined;
  const BlobClass = typeof Blob === "function" ? Blob : undefined;
  const FileClass = typeof File === "function" ? File : undefined;

  function refuse(what) {
    throw internal.domException(what + " cannot be cloned", "DataCloneError");
  }

  function isArrayBuffer(value) {
    try {
      bufferByteLength.call(value);
      return true;
    } catch (error) {
      return false;
    }
  }

  function isDetached(buffer) {
    return bufferDetached !== undefined && bufferDetached.call(buffer);
  }

  function copyBuffer(buffer) {
    if (isDetached(buffer)) refuse("A detached ArrayBuffer");
    const length = bufferByteLength.call(buffer);
    const copy = bufferResizable !== undefined && bufferResizable.call(buffer) ?
      new NativeArrayBuffer(length, { maxByteLength: bufferMaxByteLength.call(buffer) }) :
      new NativeArrayBuffer(length);
    if (length > 0) typedArraySet.call(new NativeUint8Array(copy), new NativeUint8Array(buffer));
    return copy;
  }

  function cloneView(value, memory) {
    if (toStringOf.call(value) === "[object DataView]")
      return new NativeDataView(clone(viewBuffer.call(value), memory), viewOffset.call(value),
        viewByteLength.call(value));
    const name = typedArrayTag.call(value);
    const Constructor = typedArrays[name];
    if (Constructor === undefined) refuse(name);
    return new Constructor(clone(typedArrayBuffer.call(value), memory), typedArrayOffset.call(value),
      typedArrayLength.call(value));
  }

  // The error's kind by its name (other names become "Error") and its
  // own message.
  function cloneError(value) {
    const name = value.name;
    const Constructor = typeof name === "string" && hasOwn.call(errorConstructors, name) ?
      errorConstructors[name] : Error;
    const descriptor = Object.getOwnPropertyDescriptor(value, "message");
    if (descriptor === undefined || !("value" in descriptor)) return new Constructor();
    return new Constructor(String(descriptor.value));
  }

  function platformCopy(value, tag) {
    if (DOMExceptionClass !== undefined && (value instanceof DOMExceptionClass || tag === "[object DOMException]"))
      return new DOMExceptionClass(String(value.message), String(value.name));
    if (FileClass !== undefined && value instanceof FileClass)
      return new FileClass([value], value.name, { type: value.type, lastModified: value.lastModified });
    if (BlobClass !== undefined && value instanceof BlobClass) return new BlobClass([value], { type: value.type });
    const hooks = internal.cloneHooks;
    if (hooks === undefined) return undefined;
    for (const hook of hooks) {
      const copy = hook(value);
      if (copy !== undefined) return copy;
    }
    return undefined;
  }

  function properties(source, copy, memory) {
    for (const key of keysOf(source)) copy[key] = clone(source[key], memory);
    return copy;
  }

  function clone(value, memory) {
    if (typeof value === "symbol") refuse("A symbol");
    if (typeof value === "function") refuse("A function");
    if (typeof value !== "object" || value === null) return value;
    if (memory.has(value)) return memory.get(value);
    let copy;
    if (isArray(value)) {
      copy = new Array(value.length);
      memory.set(value, copy);
      return properties(value, copy, memory);
    }
    if (isView(value)) {
      copy = cloneView(value, memory);
      memory.set(value, copy);
      return copy;
    }
    if (isArrayBuffer(value)) {
      copy = copyBuffer(value);
      memory.set(value, copy);
      return copy;
    }
    const tag = toStringOf.call(value);
    switch (tag) {
      case "[object Boolean]": copy = new Boolean(value.valueOf()); break;
      case "[object Number]": copy = new Number(value.valueOf()); break;
      case "[object String]": copy = new String(value.valueOf()); break;
      case "[object BigInt]": copy = Object(value.valueOf()); break;
      case "[object Date]": copy = new NativeDate(getTime.call(value)); break;
      case "[object RegExp]": copy = new NativeRegExp(sourceOf.call(value), flagsOf.call(value)); break;
      case "[object Map]": {
        const map = new NativeMap();
        memory.set(value, map);
        const entries = [];
        mapForEach.call(value, function (item, key) { entries.push(key, item); });
        for (let index = 0; index < entries.length; index += 2)
          mapSet.call(map, clone(entries[index], memory), clone(entries[index + 1], memory));
        return map;
      }
      case "[object Set]": {
        const set = new NativeSet();
        memory.set(value, set);
        const items = [];
        setForEach.call(value, function (item) { items.push(item); });
        for (const item of items) setAdd.call(set, clone(item, memory));
        return set;
      }
      case "[object Error]": copy = cloneError(value); break;
      case "[object Object]":
        copy = platformCopy(value, tag);
        if (copy !== undefined) break;
        copy = {};
        memory.set(value, copy);
        return properties(value, copy, memory);
      default:
        copy = platformCopy(value, tag);
        if (copy === undefined) refuse(tag.slice(8, -1));
    }
    memory.set(value, copy);
    return copy;
  }

  // The transfer list of a sequence or of a StructuredSerializeOptions
  // dictionary.
  function transferListOf(transferOrOptions) {
    let transfer = transferOrOptions;
    if (transfer !== null && typeof transfer === "object" && !(iterator in transfer)) transfer = transfer.transfer;
    if (transfer === undefined || transfer === null) return [];
    return arrayFrom(transfer);
  }

  // Clones value with the transfer list's ArrayBuffers moved and its
  // MessagePorts replaced by receivePorts(ports) (the receiving side's
  // ports, in order). Returns { data, ports }.
  function cloneTransferring(value, transferOrOptions, receivePorts) {
    const list = transferListOf(transferOrOptions);
    const memory = new NativeMap();
    const seen = new NativeSet();
    const buffers = [];
    const ports = [];
    for (const item of list) {
      if (item === null || (typeof item !== "object" && typeof item !== "function"))
        throw new TypeError("Failed to execute 'structuredClone': Value at index " + list.indexOf(item) +
          " does not have a transferable type.");
      const port = toStringOf.call(item) === "[object MessagePort]";
      const buffer = !port && isArrayBuffer(item);
      if (!port && !buffer) continue;
      if (seen.has(item))
        throw internal.domException("An object appears more than once in the transfer list.", "DataCloneError");
      seen.add(item);
      if (buffer) {
        if (isDetached(item)) refuse("A detached ArrayBuffer");
        buffers.push(item);
      } else
        ports.push(item);
    }
    const received = ports.length === 0 ? [] : receivePorts(ports);
    for (let index = 0; index < ports.length; index++) memory.set(ports[index], received[index]);
    for (const buffer of buffers) memory.set(buffer, copyBuffer(buffer));
    const data = clone(value, memory);
    for (const buffer of buffers) bufferTransfer.call(buffer);
    return { data: data, ports: received };
  }

  internal.transferListOf = transferListOf;
  internal.cloneTransferring = cloneTransferring;
  // structuredClone(value, { transfer }): ports moved within the realm.
  internal.structuredClone = function structuredClone(value, options) {
    return cloneTransferring(value, options, function (ports) {
      return ports.map(function (port) { return internal.movePort(port); });
    }).data;
  };
})
