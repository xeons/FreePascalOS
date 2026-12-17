// Shared helpers of the platform scripts (Web.Script.Platform runs every
// platform/*.js in file name order, each a function of the natives, the
// global object and this shared object). Interfaces written here behave
// like WebIDL ones: their members are accessor pairs and methods on the
// prototype, not enumerable on instances, constructors that cannot be
// called throw "Illegal constructor", and their functions read as native
// code.
(function (natives, global, internal) {
  "use strict";
  const defineProperty = Object.defineProperty;

  // A data property as WebIDL makes one: writable, configurable, not
  // enumerable on the global.
  internal.define = function (target, name, value) {
    defineProperty(target, name, { value: value, writable: true, configurable: true, enumerable: false });
  };

  // A [Replaceable] readonly attribute of the window.
  internal.defineGetter = function (target, name, getter, enumerable) {
    defineProperty(target, name, {
      get: getter,
      set: function (value) {
        defineProperty(this, name, { value: value, writable: true, configurable: true, enumerable: true });
      },
      configurable: true,
      enumerable: enumerable !== false
    });
  };

  // A readonly attribute of the window that is not [Replaceable]
  // (crypto, localStorage): a getter alone, so assigning does nothing.
  internal.defineReadonly = function (target, name, getter) {
    defineProperty(target, name, { get: getter, configurable: true, enumerable: true });
  };

  // Makes a class's prototype members WebIDL-like: methods not
  // enumerable is what class syntax gives already; accessors become
  // enumerable as in WebIDL, and the class gets its toStringTag.
  internal.finishInterface = function (Class, name) {
    const prototype = Class.prototype;
    for (const key of Object.getOwnPropertyNames(prototype)) {
      if (key === "constructor") continue;
      const descriptor = Object.getOwnPropertyDescriptor(prototype, key);
      descriptor.enumerable = true;
      defineProperty(prototype, key, descriptor);
    }
    defineProperty(prototype, Symbol.toStringTag, { value: name, configurable: true });
    internal.define(global, name, Class);
    return Class;
  };

  // Dispatches an event the user agent fires (a message from
  // postMessage, a socket's open, a request's progress): isTrusted is
  // true, as for the engine's own events. Script's dispatchEvent makes
  // it false, and page scripts cannot reach this.
  const dispatchTrusted = natives.dispatchTrusted;
  internal.fire = function (target, event) {
    const outcome = dispatchTrusted === undefined ? undefined : dispatchTrusted(target, event);
    return outcome === undefined ? target.dispatchEvent(event) : outcome;
  };

  // The token interfaces made only by the engine pass to their
  // constructors; script calling them gets a TypeError.
  internal.token = Symbol("platform");
  internal.illegal = function () {
    throw new TypeError("Illegal constructor");
  };

  internal.toByteString = function (value) {
    const text = String(value);
    for (let index = 0; index < text.length; index++)
      if (text.charCodeAt(index) > 255) throw new TypeError("Cannot convert to a ByteString: " + text);
    return text;
  };

  internal.domException = function (message, name) {
    return new DOMException(message, name);
  };

  // UTF-8 bytes of a string (USVString conversion first).
  internal.encodeText = function (text) {
    return new TextEncoder().encode(String(text));
  };
  internal.decodeText = function (bytes) {
    return new TextDecoder().decode(bytes);
  };

  // By the internal slots, so a dedicated worker's buffers (another
  // realm's) count too.
  const arrayBufferByteLength = Object.getOwnPropertyDescriptor(ArrayBuffer.prototype, "byteLength").get;
  const typedArrayName = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(Uint8Array.prototype),
    Symbol.toStringTag).get;
  internal.isArrayBuffer = function (value) {
    if (value === null || typeof value !== "object") return false;
    try {
      arrayBufferByteLength.call(value);
      return true;
    } catch (error) {
      return false;
    }
  };
  // The TypedArray's kind ("Uint8Array"...), or undefined for anything else.
  internal.typedArrayName = function (value) {
    return typedArrayName.call(value);
  };
  internal.isBufferSource = function (value) {
    return internal.isArrayBuffer(value) || ArrayBuffer.isView(value);
  };
  // A copy of a BufferSource's bytes.
  internal.bufferBytes = function (value) {
    if (internal.isArrayBuffer(value)) return new Uint8Array(ArrayBuffer.prototype.slice.call(value, 0));
    return new Uint8Array(value.buffer.slice(value.byteOffset, value.byteOffset + value.byteLength));
  };

  internal.queueTask = function (callback) {
    global.setTimeout(callback, 0);
  };

  // A task of the environment's own, never clamped like nested timers (a
  // timer where the environment has none).
  const environmentTasks = new Map();
  let nextEnvironmentTask = 1;
  natives.onQueuedTask = function (id) {
    const callback = environmentTasks.get(id);
    if (callback === undefined) return;
    environmentTasks.delete(id);
    callback();
  };
  internal.queueEnvironmentTask = function (callback) {
    const id = nextEnvironmentTask++;
    environmentTasks.set(id, callback);
    if (typeof natives.queueTask !== "function" || !natives.queueTask(id))
      global.setTimeout(function () { natives.onQueuedTask(id); }, 0);
  };

  // An event handler IDL attribute (HTML Standard 8.1.8.1) of a platform
  // interface: one listener is added the first time a handler is set,
  // and it calls whatever handler is current.
  internal.defineHandler = function (prototype, name) {
    const states = new WeakMap();
    defineProperty(prototype, "on" + name, {
      get: function () {
        const state = states.get(this);
        return state === undefined ? null : state.handler;
      },
      set: function (value) {
        let state = states.get(this);
        const handler = typeof value === "function" || (value !== null && typeof value === "object") ? value : null;
        if (state === undefined) {
          if (handler === null) return;
          state = { handler: null };
          states.set(this, state);
          this.addEventListener(name, function (event) {
            const current = state.handler;
            if (current === null) return;
            const result = typeof current === "function" ? current.call(this, event) : undefined;
            if (result === false) event.preventDefault();
          });
        }
        state.handler = handler;
      },
      configurable: true,
      enumerable: true
    });
  };

  // ProgressEvent (XMLHttpRequest Standard 6), used by FileReader and
  // XMLHttpRequest.
  const progressData = new WeakMap();
  class ProgressEvent extends Event {
    constructor(type, eventInitDict) {
      super(type, eventInitDict);
      const init = eventInitDict == null ? {} : eventInitDict;
      progressData.set(this, { lengthComputable: !!init.lengthComputable, loaded: Number(init.loaded) || 0,
        total: Number(init.total) || 0 });
    }
    get lengthComputable() { return progressData.get(this).lengthComputable; }
    get loaded() { return progressData.get(this).loaded; }
    get total() { return progressData.get(this).total; }
  }
  internal.finishInterface(ProgressEvent, "ProgressEvent");

  // ErrorEvent (HTML Standard 8.1.4.6), and reporting an exception: an
  // uncaught exception fires one at the global; a listener that cancels
  // it (or an onerror handler that returns true) keeps it off the
  // console. natives.onReportException(error) answers whether it was
  // cancelled (TBindingContext.ReportException calls it).
  const errorData = new WeakMap();
  class ErrorEvent extends Event {
    constructor(type, eventInitDict) {
      super(type, eventInitDict);
      const init = eventInitDict == null ? {} : eventInitDict;
      errorData.set(this, {
        message: init.message === undefined ? "" : String(init.message),
        filename: init.filename === undefined ? "" : String(init.filename),
        lineno: init.lineno === undefined ? 0 : init.lineno >>> 0,
        colno: init.colno === undefined ? 0 : init.colno >>> 0,
        error: init.error === undefined ? undefined : init.error
      });
    }
    get message() { return errorData.get(this).message; }
    get filename() { return errorData.get(this).filename; }
    get lineno() { return errorData.get(this).lineno; }
    get colno() { return errorData.get(this).colno; }
    get error() { return errorData.get(this).error; }
  }
  internal.finishInterface(ErrorEvent, "ErrorEvent");

  // Where an error was thrown, from its stack's first frame
  // ("at name (URL:line:column)" or "at URL (inline script 2):line:column").
  function errorLocation(error) {
    const location = { filename: "", lineno: 0, colno: 0 };
    let stack;
    try {
      stack = error !== null && typeof error === "object" ? error.stack : undefined;
    } catch (ignored) {
      stack = undefined;
    }
    if (typeof stack !== "string") return location;
    const match = /^\s*at (\S+) \(inline script \d+\):(\d+):(\d+)\s*$/m.exec(stack) ||
      /^\s*at (?:.* \()?(\S+?):(\d+):(\d+)\)?\s*$/m.exec(stack);
    if (match !== null) {
      location.filename = match[1];
      location.lineno = Number(match[2]);
      location.colno = Number(match[3]);
    }
    return location;
  }
  function errorMessage(error) {
    try {
      if (error !== null && typeof error === "object" && typeof error.name === "string" &&
        typeof error.message === "string")
        return "Uncaught " + error.name + (error.message === "" ? "" : ": " + error.message);
      return "Uncaught " + String(error);
    } catch (ignored) {
      return "Uncaught exception";
    }
  }
  natives.onReportException = function (error) {
    if (typeof global.dispatchEvent !== "function") return false;
    const location = errorLocation(error);
    const event = new ErrorEvent("error", { cancelable: true, message: errorMessage(error),
      filename: location.filename, lineno: location.lineno, colno: location.colno, error: error });
    return !global.dispatchEvent(event);
  };
  // PromiseRejectionEvent and "notify about rejected promises" (HTML
  // 8.1.4.7): TBindingContext.ReportUnhandledRejections hands over each
  // promise left rejected at a checkpoint; a task fires
  // unhandledrejection at the global unless the promise got a handler
  // meanwhile, and a rejection no listener cancels goes to the console.
  // A promise still unhandled after its event joins the outstanding set;
  // when it gets a handler later (onRejectionHandled) a task fires
  // rejectionhandled.
  const outstandingRejections = new WeakMap();
  const rejectionData = new WeakMap();
  class PromiseRejectionEvent extends Event {
    constructor(type, eventInitDict) {
      if (arguments.length < 2) throw new TypeError("PromiseRejectionEvent needs a type and an init dictionary");
      if (eventInitDict === null || typeof eventInitDict !== "object" || !("promise" in eventInitDict))
        throw new TypeError("PromiseRejectionEventInit needs a promise");
      super(type, eventInitDict);
      const promise = eventInitDict.promise;
      if (promise === null || (typeof promise !== "object" && typeof promise !== "function"))
        throw new TypeError("PromiseRejectionEventInit.promise must be an object");
      rejectionData.set(this, { promise: promise, reason: eventInitDict.reason });
    }
    get promise() { return rejectionData.get(this).promise; }
    get reason() { return rejectionData.get(this).reason; }
  }
  internal.finishInterface(PromiseRejectionEvent, "PromiseRejectionEvent");
  natives.onUnhandledRejection = function (promise, reason) {
    if (typeof global.dispatchEvent !== "function") {
      natives.reportUnhandledRejection(reason);
      return true;
    }
    internal.queueTask(function () {
      if (natives.promiseIsHandled(promise)) return;
      const event = new PromiseRejectionEvent("unhandledrejection",
        { cancelable: true, promise: promise, reason: reason });
      if (global.dispatchEvent(event)) natives.reportUnhandledRejection(reason);
      if (!natives.promiseIsHandled(promise)) outstandingRejections.set(promise, reason);
    });
    return true;
  };
  natives.onRejectionHandled = function (promise) {
    if (!outstandingRejections.has(promise)) return;
    const reason = outstandingRejections.get(promise);
    outstandingRejections.delete(promise);
    if (typeof global.dispatchEvent !== "function") return;
    internal.queueTask(function () {
      global.dispatchEvent(new PromiseRejectionEvent("rejectionhandled",
        { promise: promise, reason: reason }));
    });
  };
  // A module script's events (HTML: execute the script element): a
  // graph that could not be fetched fires error at the element; a parse
  // or resolution error, or a throw, is reported at the window; an
  // external script fires load once Started settles, which is when the
  // graph loaded and evaluation began (a top-level await does not hold
  // the script's load event nor the document's).
  natives.onModuleScriptSettled = function (element, evaluation, external, started) {
    let failedToFetch = false;
    // A throw (now or after an await) is reported when the evaluation
    // rejects; this reaction comes before Started's.
    evaluation.then(undefined, function (error) {
      if (error instanceof TypeError && /^cannot load /.test(error.message)) {
        failedToFetch = true;
        return;
      }
      natives.reportError(error);
    });
    started.then(function () {
      if (external) internal.fire(element, new Event("load"));
      natives.moduleScriptSettled();
    }, function () {
      // The graph did not load (error), or did not parse or link, or
      // threw before any await (reported above, then load).
      Promise.resolve().then(function () {
        if (failedToFetch) internal.fire(element, new Event("error"));
        else if (external) internal.fire(element, new Event("load"));
        natives.moduleScriptSettled();
      });
    });
    return true;
  };

  if (typeof global.reportError !== "function")
    internal.define(global, "reportError", function reportError(e) {
      if (arguments.length === 0) throw new TypeError("reportError needs an argument");
      natives.reportError(e);
    });
})
