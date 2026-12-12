// Web Locks API: navigator.locks (LockManager: request, query) and Lock,
// secure contexts only. The lock manager is the storage service's
// (Web.Locks), which every process of the browser shares, so an
// origin's locks hold across its windows, workers and processes; a
// request goes to it at once, and its grant (or a steal of a held lock)
// comes back as a notice. The callback runs in a task of its own with
// the Lock (or null when ifAvailable finds the lock taken); the lock is
// released when the callback's promise settles, and request's promise
// settles with it. A context that goes loses its locks (the service is
// told its client closed). Dedicated workers use their window's
// navigator, so their locks are the window's.
(function (natives, global, internal) {
  "use strict";
  const backend = internal.idbBackend;
  if (backend === undefined || !global.isSecureContext) return;
  const token = internal.token;
  const LockOp = { Request: 26, Release: 27, Abort: 28, Query: 29 };
  const Notice = { Granted: 4, Stolen: 5 };
  const Outcome = { Queued: 1, NotAvailable: 2 };
  const modes = ["exclusive", "shared"];

  // This context's id, which query() reports for its locks and requests.
  const clientId = global.crypto.randomUUID();
  const requests = new Map();
  let nextToken = 1;

  function fail(name, message) {
    return Promise.reject(new DOMException("Failed to execute 'request' on 'LockManager': " + message, name));
  }

  const lockData = new WeakMap();
  class Lock {
    constructor() {
      internal.illegal();
    }
    get name() { return data(this).name; }
    get mode() { return data(this).mode; }
  }
  function data(lock) {
    const record = lockData.get(lock);
    if (record === undefined) throw new TypeError("Illegal invocation");
    return record;
  }
  internal.finishInterface(Lock, "Lock");
  function makeLock(name, mode) {
    const lock = Object.create(Lock.prototype);
    lockData.set(lock, { name: name, mode: mode });
    return lock;
  }

  function send(operation, write) {
    const writer = new backend.RequestWriter(operation);
    if (write !== undefined) write(writer);
    return backend.call(writer);
  }

  // The callback with the lock (or null), in a task; the request's
  // promise follows the callback's result, and the lock goes when it
  // settles.
  function runCallback(record, lock) {
    backend.queueTask(function () {
      let result;
      try {
        result = record.callback.call(undefined, lock);
      } catch (error) {
        result = Promise.reject(error);
      }
      const settled = Promise.resolve(result);
      if (lock === null) {
        record.resolve(settled);
        return;
      }
      settled.then(function () {}, function () {}).then(function () {
        if (record.state === "held") {
          record.state = "released";
          requests.delete(record.token);
          try {
            send(LockOp.Release, function (writer) { writer.u32(record.token); });
          } catch (ignored) {
          }
        }
        record.resolve(settled);
      });
    });
  }

  backend.onNotice(Notice.Granted, function (reader) {
    const record = requests.get(reader.u32());
    if (record === undefined || record.state !== "queued") return;
    record.state = "held";
    runCallback(record, makeLock(record.name, record.mode));
  });
  backend.onNotice(Notice.Stolen, function (reader) {
    const record = requests.get(reader.u32());
    if (record === undefined || record.state !== "held") return;
    record.state = "stolen";
    requests.delete(record.token);
    record.reject(new DOMException("The lock was stolen by another request.", "AbortError"));
  });

  class LockManager {
    constructor() {
      if (arguments[0] !== token) internal.illegal();
    }
    request(name, options) {
      const callback = arguments[2];
      if (!(this instanceof LockManager)) return Promise.reject(new TypeError("Illegal invocation"));
      if (arguments.length < 2)
        return Promise.reject(new TypeError("Failed to execute 'request' on 'LockManager': 2 arguments required."));
      let settings = options;
      let run = callback;
      if (arguments.length === 2) {
        run = options;
        settings = undefined;
      }
      const lockName = String(name);
      let mode = "exclusive", ifAvailable = false, steal = false, signal;
      try {
        if (settings !== undefined && settings !== null) {
          if (typeof settings !== "object" && typeof settings !== "function")
            throw new TypeError("Failed to execute 'request' on 'LockManager': The options are not an object.");
          ifAvailable = Boolean(settings.ifAvailable);
          if (settings.mode !== undefined) {
            mode = String(settings.mode);
            if (modes.indexOf(mode) < 0)
              throw new TypeError("Failed to execute 'request' on 'LockManager': '" + mode +
                "' is not a valid enum value of type LockMode.");
          }
          signal = settings.signal;
          if (signal !== undefined && !(signal instanceof global.AbortSignal))
            throw new TypeError("Failed to execute 'request' on 'LockManager': member signal is not of type " +
              "AbortSignal.");
          steal = Boolean(settings.steal);
        }
        if (typeof run !== "function")
          throw new TypeError("Failed to execute 'request' on 'LockManager': The callback is not a function.");
      } catch (error) {
        return Promise.reject(error);
      }
      if (!backend.allowed()) return fail("SecurityError", "Access to the Locks API is denied in this context.");
      if (lockName.charAt(0) === "-") return fail("NotSupportedError", "Names starting with '-' are reserved.");
      if (steal && ifAvailable) return fail("NotSupportedError", "The 'steal' and 'ifAvailable' options cannot be used together.");
      if (steal && mode !== "exclusive")
        return fail("NotSupportedError", "The 'steal' option may only be used with 'exclusive' locks.");
      if (signal !== undefined && (steal || ifAvailable))
        return fail("NotSupportedError", "The 'signal' option cannot be used with 'steal' or 'ifAvailable'.");
      if (signal !== undefined && signal.aborted) return Promise.reject(signal.reason);

      const record = { token: nextToken++, name: lockName, mode: mode, callback: run, state: "queued" };
      const promise = new Promise(function (resolve, reject) {
        record.resolve = resolve;
        record.reject = reject;
      });
      requests.set(record.token, record);
      let reply;
      try {
        reply = send(LockOp.Request, function (writer) {
          writer.u32(record.token);
          writer.name(lockName);
          writer.byte(mode === "shared" ? 1 : 0);
          writer.boolean(ifAvailable);
          writer.boolean(steal);
          writer.name(clientId);
        });
      } catch (error) {
        requests.delete(record.token);
        return Promise.reject(error);
      }
      if (reply.byte() === Outcome.NotAvailable) {
        record.state = "unavailable";
        requests.delete(record.token);
        runCallback(record, null);
      } else if (signal !== undefined) {
        // Until the grant reaches this context the request is still
        // waiting here: a lock the service granted meanwhile is given back.
        internal.onAbort(signal, function () {
          if (record.state !== "queued") return;
          try {
            const removed = send(LockOp.Abort, function (writer) { writer.u32(record.token); }).boolean();
            if (!removed) send(LockOp.Release, function (writer) { writer.u32(record.token); });
          } catch (ignored) {
          }
          record.state = "aborted";
          requests.delete(record.token);
          record.reject(signal.reason);
        });
      }
      return promise;
    }
    query() {
      if (!(this instanceof LockManager)) return Promise.reject(new TypeError("Illegal invocation"));
      if (!backend.allowed())
        return Promise.reject(new DOMException("Access to the Locks API is denied in this context.", "SecurityError"));
      try {
        const reader = send(LockOp.Query);
        const readList = function () {
          const list = [];
          const count = reader.u32();
          for (let index = 0; index < count; index++) {
            const name = reader.name();
            const mode = modes[reader.byte()] || "exclusive";
            list.push({ name: name, mode: mode, clientId: reader.name() });
          }
          return list;
        };
        const held = readList();
        return Promise.resolve({ held: held, pending: readList() });
      } catch (error) {
        return Promise.reject(error);
      }
    }
  }
  internal.finishInterface(LockManager, "LockManager");

  let manager = null;
  const NavigatorPrototype = global.Navigator === undefined ? null : global.Navigator.prototype;
  if (NavigatorPrototype !== null)
    Object.defineProperty(NavigatorPrototype, "locks", {
      get: function () {
        if (this === null || typeof this !== "object" || this === NavigatorPrototype)
          throw new TypeError("Illegal invocation");
        if (manager === null) manager = new LockManager(token);
        return manager;
      },
      configurable: true,
      enumerable: true
    });
})
