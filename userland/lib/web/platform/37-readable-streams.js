// Streams Standard, part one: readable streams - ReadableStream (default
// and byte streams, tee, async iteration, ReadableStream.from),
// ReadableStreamDefaultReader, ReadableStreamBYOBReader,
// ReadableStreamDefaultController, ReadableByteStreamController,
// ReadableStreamBYOBRequest, and the queuing strategies. The abstract
// operations follow the standard's names; what the writable and
// transform streams (38-, 39-) and the other platform scripts need is
// in internal.streams.
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;
  const streams = internal.streams = {};

  // ---- Helpers ----

  // Each stream object's internal slots.
  const slots = new WeakMap();
  streams.slots = slots;
  function slotsOf(object, kind) {
    const record = object !== null && typeof object === "object" ? slots.get(object) : undefined;
    if (record === undefined || record.kind !== kind) throw new TypeError("Illegal invocation");
    return record;
  }
  function has(object, kind) {
    const record = object !== null && typeof object === "object" ? slots.get(object) : undefined;
    return record !== undefined && record.kind === kind;
  }
  streams.slotsOf = slotsOf;
  streams.has = has;

  function newPromise() {
    let resolve, reject;
    const promise = new Promise(function (yes, no) { resolve = yes; reject = no; });
    return { promise: promise, resolve: resolve, reject: reject };
  }
  function resolved(value) { return Promise.resolve(value); }
  function rejected(reason) { return Promise.reject(reason); }
  // Promise.prototype.then and Function.prototype.call as they were: a
  // page patching them does not change what the streams do.
  const promiseThen = Promise.prototype.then;
  const reflectApply = Reflect.apply;
  function thenOf(promise, onFulfilled, onRejected) {
    return reflectApply(promiseThen, promise, [onFulfilled, onRejected]);
  }
  function markHandled(promise) { thenOf(promise, undefined, function () {}); }
  // A deferred promise with its state readable (the writers' ready and
  // closed promises are replaced and inspected).
  function deferred() {
    const record = newPromise();
    record.state = "pending";
    const resolve = record.resolve, reject = record.reject;
    record.resolve = function (value) { if (record.state === "pending") { record.state = "fulfilled"; resolve(value); } };
    record.reject = function (reason) { if (record.state === "pending") { record.state = "rejected"; reject(reason); } };
    return record;
  }
  function deferredRejected(reason) {
    const record = deferred();
    record.reject(reason);
    markHandled(record.promise);
    return record;
  }
  function deferredResolved(value) {
    const record = deferred();
    record.resolve(value);
    return record;
  }
  // Calls a promise-returning step; a throw becomes a rejection.
  function promiseCall(method, receiver, args) {
    if (method === undefined) return resolved(undefined);
    try {
      return resolved(reflectApply(method, receiver, args));
    } catch (error) {
      return rejected(error);
    }
  }
  function uponPromise(promise, onFulfilled, onRejected) {
    thenOf(thenOf(promise, onFulfilled, onRejected), undefined, function () {});
  }
  Object.assign(streams, { thenOf: thenOf, reflectApply: reflectApply, newPromise: newPromise, resolved: resolved, rejected: rejected, markHandled: markHandled,
    deferred: deferred, deferredRejected: deferredRejected, deferredResolved: deferredResolved,
    promiseCall: promiseCall, uponPromise: uponPromise });

  // A dictionary member's function (TypeError if present and not one).
  function memberFunction(dictionary, name, context) {
    const value = dictionary[name];
    if (value === undefined || value === null) return undefined;
    if (typeof value !== "function") throw new TypeError(context + ": member " + name + " is not a function.");
    return value;
  }
  streams.memberFunction = memberFunction;

  function dictionaryOf(value, context) {
    if (value === undefined || value === null) return {};
    if (typeof value !== "object" && typeof value !== "function")
      throw new TypeError(context + ": the argument is not an object.");
    return value;
  }
  streams.dictionaryOf = dictionaryOf;

  // QueuingStrategy: highWaterMark (unrestricted double), size.
  function strategyOf(strategy, context) {
    const dictionary = dictionaryOf(strategy, context);
    const highWaterMark = dictionary.highWaterMark;
    const size = dictionary.size;
    if (size !== undefined && typeof size !== "function")
      throw new TypeError(context + ": member size is not a function.");
    return { highWaterMark: highWaterMark === undefined ? undefined : Number(highWaterMark), size: size };
  }
  function extractHighWaterMark(strategy, defaultValue) {
    if (strategy.highWaterMark === undefined) return defaultValue;
    const value = strategy.highWaterMark;
    if (Number.isNaN(value) || value < 0) throw new RangeError("The high water mark must be a non-negative number.");
    return value;
  }
  function extractSizeAlgorithm(strategy) {
    const size = strategy.size;
    if (size === undefined) return function () { return 1; };
    return function (chunk) { return size(chunk); };
  }
  Object.assign(streams, { strategyOf: strategyOf, extractHighWaterMark: extractHighWaterMark,
    extractSizeAlgorithm: extractSizeAlgorithm });

  // Queue-with-sizes.
  function dequeueValue(container) {
    const pair = container.queue.shift();
    container.queueTotalSize -= pair.size;
    if (container.queueTotalSize < 0) container.queueTotalSize = 0;
    return pair.value;
  }
  function enqueueValueWithSize(container, value, size) {
    const number = Number(size);
    if (!(number >= 0) || number === Infinity) throw new RangeError("The chunk's size is not a finite, non-negative number.");
    container.queue.push({ value: value, size: number });
    container.queueTotalSize += number;
  }
  function peekQueueValue(container) { return container.queue[0].value; }
  function resetQueue(container) {
    container.queue = [];
    container.queueTotalSize = 0;
  }
  Object.assign(streams, { dequeueValue: dequeueValue, enqueueValueWithSize: enqueueValueWithSize,
    peekQueueValue: peekQueueValue, resetQueue: resetQueue });

  function transferArrayBuffer(buffer) { return buffer.transfer(); }
  function isDetached(buffer) { return buffer.detached === true; }
  function canTransfer(buffer) { return !isDetached(buffer) && !(buffer instanceof global.SharedArrayBuffer); }
  function copyBytes(destination, destinationOffset, source, sourceOffset, count) {
    new Uint8Array(destination).set(new Uint8Array(source, sourceOffset, count), destinationOffset);
  }
  function cloneArrayBufferView(view) {
    const buffer = view.buffer.slice(view.byteOffset, view.byteOffset + view.byteLength);
    return new view.constructor(buffer, 0, view.byteLength / (view.BYTES_PER_ELEMENT || 1));
  }
  function elementSize(view) { return view instanceof DataView ? 1 : view.BYTES_PER_ELEMENT; }

  // ---- ReadableStream ----

  function initializeReadableStream(stream) {
    const record = { kind: "ReadableStream", state: "readable", reader: undefined, storedError: undefined,
      disturbed: false, controller: undefined };
    slots.set(stream, record);
    return record;
  }
  function isReadableStreamLocked(stream) { return slots.get(stream).reader !== undefined; }

  class ReadableStream {
    constructor(underlyingSource, strategy) {
      const context = "Failed to construct 'ReadableStream'";
      const source = underlyingSource === undefined ? null : underlyingSource;
      if (underlyingSource === null || (source !== null && typeof source !== "object" && typeof source !== "function"))
        throw new TypeError(context + ": the underlying source is not an object.");
      // The strategy is converted first (it is an IDL dictionary argument),
      // then the source's members in the IDL dictionary's order.
      const strategyRecord = strategyOf(strategy, context);
      const dictionary = source === null ? {} : source;
      const autoAllocate = dictionary.autoAllocateChunkSize;
      const cancel = memberFunction(dictionary, "cancel", context);
      const pull = memberFunction(dictionary, "pull", context);
      const start = memberFunction(dictionary, "start", context);
      const type = dictionary.type === undefined ? undefined : String(dictionary.type);
      if (type !== undefined && type !== "bytes")
        throw new TypeError(context + ": '" + type + "' is not a valid enum value of type ReadableStreamType.");
      initializeReadableStream(this);
      if (type === "bytes") {
        if (strategyRecord.size !== undefined)
          throw new RangeError(context + ": The strategy for a byte stream cannot have a size function.");
        const highWaterMark = extractHighWaterMark(strategyRecord, 0);
        let autoAllocateChunkSize;
        if (autoAllocate !== undefined) {
          autoAllocateChunkSize = Number(autoAllocate);
          if (!Number.isFinite(autoAllocateChunkSize) || autoAllocateChunkSize < 0)
            throw new TypeError(context + ": autoAllocateChunkSize is out of range.");
          autoAllocateChunkSize = Math.trunc(autoAllocateChunkSize);
          if (autoAllocateChunkSize === 0) throw new TypeError(context + ": autoAllocateChunkSize must be greater than 0.");
        }
        setUpReadableByteStreamController(this, source, start, pull, cancel, highWaterMark, autoAllocateChunkSize);
      } else {
        const sizeAlgorithm = extractSizeAlgorithm(strategyRecord);
        const highWaterMark = extractHighWaterMark(strategyRecord, 1);
        setUpReadableStreamDefaultController(this,
          function (controller) { return start === undefined ? undefined : reflectApply(start, source, [controller]); },
          function (controller) { return promiseCall(pull, source, [controller]); },
          function (reason) { return promiseCall(cancel, source, [reason]); },
          highWaterMark, sizeAlgorithm);
      }
    }
    get locked() { return isReadableStreamLocked(checkStream(this)); }
    cancel(reason) {
      if (!has(this, "ReadableStream")) return rejected(new TypeError("Illegal invocation"));
      if (isReadableStreamLocked(this)) return rejected(new TypeError("Cannot cancel a locked stream."));
      return readableStreamCancel(this, reason);
    }
    getReader(options) {
      checkStream(this);
      const dictionary = dictionaryOf(options, "Failed to execute 'getReader' on 'ReadableStream'");
      const mode = dictionary.mode === undefined ? undefined : String(dictionary.mode);
      if (mode === undefined) return acquireReadableStreamDefaultReader(this);
      if (mode !== "byob")
        throw new TypeError("Failed to execute 'getReader' on 'ReadableStream': '" + mode + "' is not a valid " +
          "enum value of type ReadableStreamReaderMode.");
      return acquireReadableStreamBYOBReader(this);
    }
    tee() {
      checkStream(this);
      return readableStreamTee(this, false);
    }
    values(options) {
      checkStream(this);
      const dictionary = dictionaryOf(options, "Failed to execute 'values' on 'ReadableStream'");
      return createAsyncIterator(this, Boolean(dictionary.preventCancel));
    }
    static from(asyncIterable) {
      return readableStreamFromIterable(asyncIterable);
    }
  }
  function checkStream(object) {
    slotsOf(object, "ReadableStream");
    return object;
  }
  Object.defineProperty(ReadableStream.prototype, Symbol.asyncIterator, {
    value: ReadableStream.prototype.values, writable: true, configurable: true });
  internal.finishInterface(ReadableStream, "ReadableStream");
  Object.defineProperty(ReadableStream, "from", { enumerable: true });

  function readableStreamCancel(stream, reason) {
    const record = slots.get(stream);
    record.disturbed = true;
    if (record.state === "closed") return resolved(undefined);
    if (record.state === "errored") return rejected(record.storedError);
    readableStreamClose(stream);
    const reader = record.reader;
    if (reader !== undefined && has(reader, "ReadableStreamBYOBReader")) {
      const readerRecord = slots.get(reader);
      const requests = readerRecord.readIntoRequests;
      readerRecord.readIntoRequests = [];
      for (const request of requests) request.closeSteps(undefined);
    }
    const sourceCancelPromise = slots.get(record.controller).cancelSteps(reason);
    return thenOf(sourceCancelPromise, function () { return undefined; });
  }

  function readableStreamClose(stream) {
    const record = slots.get(stream);
    record.state = "closed";
    const reader = record.reader;
    if (reader === undefined) return;
    const readerRecord = slots.get(reader);
    readerRecord.closedPromise.resolve(undefined);
    if (readerRecord.kind === "ReadableStreamDefaultReader") {
      const requests = readerRecord.readRequests;
      readerRecord.readRequests = [];
      for (const request of requests) request.closeSteps();
    }
  }

  function readableStreamError(stream, error) {
    const record = slots.get(stream);
    record.state = "errored";
    record.storedError = error;
    const reader = record.reader;
    if (reader === undefined) return;
    const readerRecord = slots.get(reader);
    readerRecord.closedPromise.reject(error);
    markHandled(readerRecord.closedPromise.promise);
    if (readerRecord.kind === "ReadableStreamDefaultReader") readableStreamDefaultReaderErrorReadRequests(reader, error);
    else readableStreamBYOBReaderErrorReadIntoRequests(reader, error);
  }

  function readableStreamAddReadRequest(stream, request) { slots.get(slots.get(stream).reader).readRequests.push(request); }
  function readableStreamAddReadIntoRequest(stream, request) {
    slots.get(slots.get(stream).reader).readIntoRequests.push(request);
  }
  function readableStreamFulfillReadRequest(stream, chunk, done) {
    const readerRecord = slots.get(slots.get(stream).reader);
    const request = readerRecord.readRequests.shift();
    if (done) request.closeSteps();
    else request.chunkSteps(chunk);
  }
  function readableStreamFulfillReadIntoRequest(stream, chunk, done) {
    const readerRecord = slots.get(slots.get(stream).reader);
    const request = readerRecord.readIntoRequests.shift();
    if (done) request.closeSteps(chunk);
    else request.chunkSteps(chunk);
  }
  function readableStreamGetNumReadRequests(stream) { return slots.get(slots.get(stream).reader).readRequests.length; }
  function readableStreamGetNumReadIntoRequests(stream) {
    return slots.get(slots.get(stream).reader).readIntoRequests.length;
  }
  function readableStreamHasDefaultReader(stream) {
    const reader = slots.get(stream).reader;
    return reader !== undefined && has(reader, "ReadableStreamDefaultReader");
  }
  function readableStreamHasBYOBReader(stream) {
    const reader = slots.get(stream).reader;
    return reader !== undefined && has(reader, "ReadableStreamBYOBReader");
  }

  // ---- Readers ----

  function readableStreamReaderGenericInitialize(reader, record, stream) {
    const streamRecord = slots.get(stream);
    record.stream = stream;
    streamRecord.reader = reader;
    if (streamRecord.state === "readable") record.closedPromise = deferred();
    else if (streamRecord.state === "closed") record.closedPromise = deferredResolved(undefined);
    else record.closedPromise = deferredRejected(streamRecord.storedError);
  }
  function readableStreamReaderGenericCancel(reader, reason) {
    return readableStreamCancel(slots.get(reader).stream, reason);
  }
  function readableStreamReaderGenericRelease(reader) {
    const record = slots.get(reader);
    const stream = record.stream;
    const streamRecord = slots.get(stream);
    const error = new TypeError("The reader was released.");
    if (streamRecord.state === "readable") record.closedPromise.reject(error);
    else record.closedPromise = deferredRejected(error);
    markHandled(record.closedPromise.promise);
    slots.get(streamRecord.controller).releaseSteps();
    streamRecord.reader = undefined;
    record.stream = undefined;
  }

  class ReadableStreamDefaultReader {
    constructor(stream) {
      if (!has(stream, "ReadableStream"))
        throw new TypeError("Failed to construct 'ReadableStreamDefaultReader': parameter 1 is not of type " +
          "'ReadableStream'.");
      setUpReadableStreamDefaultReader(this, stream);
    }
    get closed() {
      if (!has(this, "ReadableStreamDefaultReader")) return rejected(new TypeError("Illegal invocation"));
      return slots.get(this).closedPromise.promise;
    }
    cancel(reason) {
      if (!has(this, "ReadableStreamDefaultReader")) return rejected(new TypeError("Illegal invocation"));
      if (slots.get(this).stream === undefined) return rejected(new TypeError("The reader has no stream."));
      return readableStreamReaderGenericCancel(this, reason);
    }
    read() {
      if (!has(this, "ReadableStreamDefaultReader")) return rejected(new TypeError("Illegal invocation"));
      if (slots.get(this).stream === undefined) return rejected(new TypeError("The reader has no stream."));
      const promise = newPromise();
      readableStreamDefaultReaderRead(this, {
        chunkSteps: function (chunk) { promise.resolve({ value: chunk, done: false }); },
        closeSteps: function () { promise.resolve({ value: undefined, done: true }); },
        errorSteps: function (error) { promise.reject(error); }
      });
      return promise.promise;
    }
    releaseLock() {
      slotsOf(this, "ReadableStreamDefaultReader");
      if (slots.get(this).stream === undefined) return;
      readableStreamDefaultReaderRelease(this);
    }
  }
  internal.finishInterface(ReadableStreamDefaultReader, "ReadableStreamDefaultReader");

  function setUpReadableStreamDefaultReader(reader, stream) {
    if (isReadableStreamLocked(stream)) throw new TypeError("The stream is locked to a reader.");
    const record = { kind: "ReadableStreamDefaultReader", stream: undefined, closedPromise: undefined, readRequests: [] };
    slots.set(reader, record);
    readableStreamReaderGenericInitialize(reader, record, stream);
  }
  function acquireReadableStreamDefaultReader(stream) {
    const reader = Object.create(ReadableStreamDefaultReader.prototype);
    setUpReadableStreamDefaultReader(reader, stream);
    return reader;
  }
  function readableStreamDefaultReaderRead(reader, request) {
    const stream = slots.get(reader).stream;
    const streamRecord = slots.get(stream);
    streamRecord.disturbed = true;
    if (streamRecord.state === "closed") request.closeSteps();
    else if (streamRecord.state === "errored") request.errorSteps(streamRecord.storedError);
    else slots.get(streamRecord.controller).pullSteps(request);
  }
  function readableStreamDefaultReaderErrorReadRequests(reader, error) {
    const record = slots.get(reader);
    const requests = record.readRequests;
    record.readRequests = [];
    for (const request of requests) request.errorSteps(error);
  }
  function readableStreamDefaultReaderRelease(reader) {
    readableStreamReaderGenericRelease(reader);
    readableStreamDefaultReaderErrorReadRequests(reader, new TypeError("The reader was released."));
  }

  class ReadableStreamBYOBReader {
    constructor(stream) {
      if (!has(stream, "ReadableStream"))
        throw new TypeError("Failed to construct 'ReadableStreamBYOBReader': parameter 1 is not of type " +
          "'ReadableStream'.");
      setUpReadableStreamBYOBReader(this, stream);
    }
    get closed() {
      if (!has(this, "ReadableStreamBYOBReader")) return rejected(new TypeError("Illegal invocation"));
      return slots.get(this).closedPromise.promise;
    }
    cancel(reason) {
      if (!has(this, "ReadableStreamBYOBReader")) return rejected(new TypeError("Illegal invocation"));
      if (slots.get(this).stream === undefined) return rejected(new TypeError("The reader has no stream."));
      return readableStreamReaderGenericCancel(this, reason);
    }
    read(view, options) {
      if (!has(this, "ReadableStreamBYOBReader")) return rejected(new TypeError("Illegal invocation"));
      if (!ArrayBuffer.isView(view)) return rejected(new TypeError("The view is not an ArrayBufferView."));
      let dictionary;
      try {
        dictionary = dictionaryOf(options, "Failed to execute 'read' on 'ReadableStreamBYOBReader'");
      } catch (error) {
        return rejected(error);
      }
      let min = dictionary.min === undefined ? 1 : Number(dictionary.min);
      if (!Number.isFinite(min) || min < 0) return rejected(new TypeError("min is out of range."));
      min = Math.trunc(min);
      if (view.byteLength === 0) return rejected(new TypeError("The view is empty."));
      if (view.buffer.byteLength === 0) return rejected(new TypeError("The view's buffer is empty."));
      if (isDetached(view.buffer)) return rejected(new TypeError("The view's buffer is detached."));
      if (min === 0) return rejected(new TypeError("min must be greater than 0."));
      if (!(view instanceof DataView)) {
        if (min > view.length) return rejected(new RangeError("min is greater than the view's length."));
      } else if (min > view.byteLength) {
        return rejected(new RangeError("min is greater than the view's byte length."));
      }
      if (slots.get(this).stream === undefined) return rejected(new TypeError("The reader has no stream."));
      const promise = newPromise();
      readableStreamBYOBReaderRead(this, view, min, {
        chunkSteps: function (chunk) { promise.resolve({ value: chunk, done: false }); },
        closeSteps: function (chunk) { promise.resolve({ value: chunk, done: true }); },
        errorSteps: function (error) { promise.reject(error); }
      });
      return promise.promise;
    }
    releaseLock() {
      slotsOf(this, "ReadableStreamBYOBReader");
      if (slots.get(this).stream === undefined) return;
      readableStreamBYOBReaderRelease(this);
    }
  }
  internal.finishInterface(ReadableStreamBYOBReader, "ReadableStreamBYOBReader");

  function setUpReadableStreamBYOBReader(reader, stream) {
    if (isReadableStreamLocked(stream)) throw new TypeError("The stream is locked to a reader.");
    if (!has(slots.get(stream).controller, "ReadableByteStreamController"))
      throw new TypeError("A BYOB reader needs a byte stream.");
    const record = { kind: "ReadableStreamBYOBReader", stream: undefined, closedPromise: undefined,
      readIntoRequests: [] };
    slots.set(reader, record);
    readableStreamReaderGenericInitialize(reader, record, stream);
  }
  function acquireReadableStreamBYOBReader(stream) {
    const reader = Object.create(ReadableStreamBYOBReader.prototype);
    setUpReadableStreamBYOBReader(reader, stream);
    return reader;
  }
  function readableStreamBYOBReaderRead(reader, view, min, request) {
    const stream = slots.get(reader).stream;
    const streamRecord = slots.get(stream);
    streamRecord.disturbed = true;
    if (streamRecord.state === "errored") request.errorSteps(streamRecord.storedError);
    else readableByteStreamControllerPullInto(streamRecord.controller, view, min, request);
  }
  function readableStreamBYOBReaderErrorReadIntoRequests(reader, error) {
    const record = slots.get(reader);
    const requests = record.readIntoRequests;
    record.readIntoRequests = [];
    for (const request of requests) request.errorSteps(error);
  }
  function readableStreamBYOBReaderRelease(reader) {
    readableStreamReaderGenericRelease(reader);
    readableStreamBYOBReaderErrorReadIntoRequests(reader, new TypeError("The reader was released."));
  }

  // ---- ReadableStreamDefaultController ----

  class ReadableStreamDefaultController {
    constructor() { internal.illegal(); }
    get desiredSize() { return readableStreamDefaultControllerGetDesiredSize(checkDefaultController(this)); }
    close() {
      checkDefaultController(this);
      if (!readableStreamDefaultControllerCanCloseOrEnqueue(this)) throw new TypeError("The stream cannot be closed.");
      readableStreamDefaultControllerClose(this);
    }
    enqueue(chunk) {
      checkDefaultController(this);
      if (!readableStreamDefaultControllerCanCloseOrEnqueue(this))
        throw new TypeError("The stream cannot take more chunks.");
      readableStreamDefaultControllerEnqueue(this, chunk);
    }
    error(e) {
      checkDefaultController(this);
      readableStreamDefaultControllerError(this, e);
    }
  }
  function checkDefaultController(object) {
    slotsOf(object, "ReadableStreamDefaultController");
    return object;
  }
  internal.finishInterface(ReadableStreamDefaultController, "ReadableStreamDefaultController");

  function setUpReadableStreamDefaultController(stream, startAlgorithm, pullAlgorithm, cancelAlgorithm,
    highWaterMark, sizeAlgorithm) {
    const controller = Object.create(ReadableStreamDefaultController.prototype);
    const record = { kind: "ReadableStreamDefaultController", stream: stream, queue: [], queueTotalSize: 0,
      started: false, closeRequested: false, pullAgain: false, pulling: false,
      strategySizeAlgorithm: sizeAlgorithm, strategyHWM: highWaterMark,
      pullAlgorithm: pullAlgorithm, cancelAlgorithm: cancelAlgorithm };
    record.cancelSteps = function (reason) {
      resetQueue(record);
      const result = record.cancelAlgorithm(reason);
      readableStreamDefaultControllerClearAlgorithms(controller);
      return result;
    };
    record.pullSteps = function (request) {
      if (record.queue.length > 0) {
        const chunk = dequeueValue(record);
        if (record.closeRequested && record.queue.length === 0) {
          readableStreamDefaultControllerClearAlgorithms(controller);
          readableStreamClose(stream);
        } else {
          readableStreamDefaultControllerCallPullIfNeeded(controller);
        }
        request.chunkSteps(chunk);
      } else {
        readableStreamAddReadRequest(stream, request);
        readableStreamDefaultControllerCallPullIfNeeded(controller);
      }
    };
    record.releaseSteps = function () {};
    slots.set(controller, record);
    slots.get(stream).controller = controller;
    const startResult = startAlgorithm(controller);
    uponPromise(resolved(startResult), function () {
      record.started = true;
      readableStreamDefaultControllerCallPullIfNeeded(controller);
    }, function (error) {
      readableStreamDefaultControllerError(controller, error);
    });
    return controller;
  }
  streams.setUpReadableStreamDefaultController = setUpReadableStreamDefaultController;

  function readableStreamDefaultControllerCallPullIfNeeded(controller) {
    if (!readableStreamDefaultControllerShouldCallPull(controller)) return;
    const record = slots.get(controller);
    if (record.pulling) {
      record.pullAgain = true;
      return;
    }
    record.pulling = true;
    uponPromise(record.pullAlgorithm(controller), function () {
      record.pulling = false;
      if (record.pullAgain) {
        record.pullAgain = false;
        readableStreamDefaultControllerCallPullIfNeeded(controller);
      }
    }, function (error) {
      readableStreamDefaultControllerError(controller, error);
    });
  }
  function readableStreamDefaultControllerShouldCallPull(controller) {
    const record = slots.get(controller);
    const stream = record.stream;
    if (!readableStreamDefaultControllerCanCloseOrEnqueue(controller)) return false;
    if (!record.started) return false;
    if (isReadableStreamLocked(stream) && readableStreamGetNumReadRequests(stream) > 0) return true;
    return readableStreamDefaultControllerGetDesiredSize(controller) > 0;
  }
  function readableStreamDefaultControllerClearAlgorithms(controller) {
    const record = slots.get(controller);
    record.pullAlgorithm = undefined;
    record.cancelAlgorithm = undefined;
    record.strategySizeAlgorithm = undefined;
  }
  function readableStreamDefaultControllerClose(controller) {
    if (!readableStreamDefaultControllerCanCloseOrEnqueue(controller)) return;
    const record = slots.get(controller);
    record.closeRequested = true;
    if (record.queue.length === 0) {
      readableStreamDefaultControllerClearAlgorithms(controller);
      readableStreamClose(record.stream);
    }
  }
  function readableStreamDefaultControllerEnqueue(controller, chunk) {
    if (!readableStreamDefaultControllerCanCloseOrEnqueue(controller)) return;
    const record = slots.get(controller);
    const stream = record.stream;
    if (isReadableStreamLocked(stream) && readableStreamGetNumReadRequests(stream) > 0) {
      readableStreamFulfillReadRequest(stream, chunk, false);
    } else {
      let chunkSize;
      try {
        chunkSize = record.strategySizeAlgorithm(chunk);
      } catch (error) {
        readableStreamDefaultControllerError(controller, error);
        throw error;
      }
      try {
        enqueueValueWithSize(record, chunk, chunkSize);
      } catch (error) {
        readableStreamDefaultControllerError(controller, error);
        throw error;
      }
    }
    readableStreamDefaultControllerCallPullIfNeeded(controller);
  }
  function readableStreamDefaultControllerError(controller, error) {
    const record = slots.get(controller);
    const stream = record.stream;
    if (slots.get(stream).state !== "readable") return;
    resetQueue(record);
    readableStreamDefaultControllerClearAlgorithms(controller);
    readableStreamError(stream, error);
  }
  function readableStreamDefaultControllerGetDesiredSize(controller) {
    const record = slots.get(controller);
    const state = slots.get(record.stream).state;
    if (state === "errored") return null;
    if (state === "closed") return 0;
    return record.strategyHWM - record.queueTotalSize;
  }
  function readableStreamDefaultControllerHasBackpressure(controller) {
    return !readableStreamDefaultControllerShouldCallPull(controller);
  }
  function readableStreamDefaultControllerCanCloseOrEnqueue(controller) {
    const record = slots.get(controller);
    return !record.closeRequested && slots.get(record.stream).state === "readable";
  }
  Object.assign(streams, {
    readableStreamDefaultControllerClose: readableStreamDefaultControllerClose,
    readableStreamDefaultControllerEnqueue: readableStreamDefaultControllerEnqueue,
    readableStreamDefaultControllerError: readableStreamDefaultControllerError,
    readableStreamDefaultControllerGetDesiredSize: readableStreamDefaultControllerGetDesiredSize,
    readableStreamDefaultControllerHasBackpressure: readableStreamDefaultControllerHasBackpressure,
    readableStreamDefaultControllerCanCloseOrEnqueue: readableStreamDefaultControllerCanCloseOrEnqueue,
    readableStreamCancel: readableStreamCancel, readableStreamClose: readableStreamClose,
    readableStreamError: readableStreamError, isReadableStreamLocked: isReadableStreamLocked,
    acquireReadableStreamDefaultReader: acquireReadableStreamDefaultReader,
    readableStreamDefaultReaderRead: readableStreamDefaultReaderRead,
    readableStreamDefaultReaderRelease: readableStreamDefaultReaderRelease,
    readableStreamReaderGenericRelease: readableStreamReaderGenericRelease,
    initializeReadableStream: initializeReadableStream
  });

  // ---- ReadableByteStreamController and ReadableStreamBYOBRequest ----

  class ReadableStreamBYOBRequest {
    constructor() { internal.illegal(); }
    get view() { return slotsOf(this, "ReadableStreamBYOBRequest").view; }
    respond(bytesWritten) {
      const record = slotsOf(this, "ReadableStreamBYOBRequest");
      let written = Number(bytesWritten);
      if (!Number.isFinite(written) || written < 0) throw new TypeError("bytesWritten is out of range.");
      written = Math.trunc(written);
      if (record.controller === undefined) throw new TypeError("This request was already answered.");
      if (isDetached(record.view.buffer)) throw new TypeError("The view's buffer is detached.");
      readableByteStreamControllerRespond(record.controller, written);
    }
    respondWithNewView(view) {
      const record = slotsOf(this, "ReadableStreamBYOBRequest");
      if (!ArrayBuffer.isView(view)) throw new TypeError("The view is not an ArrayBufferView.");
      if (record.controller === undefined) throw new TypeError("This request was already answered.");
      if (isDetached(view.buffer)) throw new TypeError("The view's buffer is detached.");
      readableByteStreamControllerRespondWithNewView(record.controller, view);
    }
  }
  internal.finishInterface(ReadableStreamBYOBRequest, "ReadableStreamBYOBRequest");

  class ReadableByteStreamController {
    constructor() { internal.illegal(); }
    get byobRequest() { return readableByteStreamControllerGetBYOBRequest(checkByteController(this)); }
    get desiredSize() { return readableByteStreamControllerGetDesiredSize(checkByteController(this)); }
    close() {
      const record = slots.get(checkByteController(this));
      if (record.closeRequested) throw new TypeError("The stream is already closing.");
      if (slots.get(record.stream).state !== "readable") throw new TypeError("The stream cannot be closed.");
      readableByteStreamControllerClose(this);
    }
    enqueue(chunk) {
      const record = slots.get(checkByteController(this));
      if (!ArrayBuffer.isView(chunk)) throw new TypeError("The chunk is not an ArrayBufferView.");
      if (chunk.byteLength === 0) throw new TypeError("The chunk is empty.");
      if (chunk.buffer.byteLength === 0) throw new TypeError("The chunk's buffer is empty.");
      if (record.closeRequested) throw new TypeError("The stream is closing.");
      if (slots.get(record.stream).state !== "readable") throw new TypeError("The stream cannot take more chunks.");
      readableByteStreamControllerEnqueue(this, chunk);
    }
    error(e) {
      checkByteController(this);
      readableByteStreamControllerError(this, e);
    }
  }
  function checkByteController(object) {
    slotsOf(object, "ReadableByteStreamController");
    return object;
  }
  internal.finishInterface(ReadableByteStreamController, "ReadableByteStreamController");

  function setUpReadableByteStreamController(stream, source, start, pull, cancel, highWaterMark,
    autoAllocateChunkSize) {
    setUpByteController(stream,
      function (controller) { return start === undefined ? undefined : reflectApply(start, source, [controller]); },
      function (controller) { return promiseCall(pull, source, [controller]); },
      function (reason) { return promiseCall(cancel, source, [reason]); },
      highWaterMark, autoAllocateChunkSize);
  }

  function setUpByteController(stream, startAlgorithm, pullAlgorithm, cancelAlgorithm, highWaterMark,
    autoAllocateChunkSize) {
    const controller = Object.create(ReadableByteStreamController.prototype);
    const record = { kind: "ReadableByteStreamController", stream: stream, queue: [], queueTotalSize: 0,
      byobRequest: null, pendingPullIntos: [], started: false, closeRequested: false, pullAgain: false,
      pulling: false, strategyHWM: highWaterMark, autoAllocateChunkSize: autoAllocateChunkSize,
      pullAlgorithm: pullAlgorithm, cancelAlgorithm: cancelAlgorithm };
    record.cancelSteps = function (reason) {
      readableByteStreamControllerClearPendingPullIntos(controller);
      resetQueue(record);
      const result = record.cancelAlgorithm(reason);
      readableByteStreamControllerClearAlgorithms(controller);
      return result;
    };
    record.pullSteps = function (request) {
      if (record.queueTotalSize > 0) {
        readableByteStreamControllerFillReadRequestFromQueue(controller, request);
        return;
      }
      const chunkSize = record.autoAllocateChunkSize;
      if (chunkSize !== undefined) {
        let buffer;
        try {
          buffer = new ArrayBuffer(chunkSize);
        } catch (error) {
          request.errorSteps(error);
          return;
        }
        record.pendingPullIntos.push({ buffer: buffer, bufferByteLength: chunkSize, byteOffset: 0,
          byteLength: chunkSize, bytesFilled: 0, minimumFill: 1, elementSize: 1, viewConstructor: Uint8Array,
          readerType: "default" });
      }
      readableStreamAddReadRequest(stream, request);
      readableByteStreamControllerCallPullIfNeeded(controller);
    };
    record.releaseSteps = function () {
      if (record.pendingPullIntos.length > 0) {
        const first = record.pendingPullIntos[0];
        first.readerType = "none";
        record.pendingPullIntos = [first];
      }
    };
    slots.set(controller, record);
    slots.get(stream).controller = controller;
    const startResult = startAlgorithm(controller);
    uponPromise(resolved(startResult), function () {
      record.started = true;
      readableByteStreamControllerCallPullIfNeeded(controller);
    }, function (error) {
      readableByteStreamControllerError(controller, error);
    });
    return controller;
  }
  streams.setUpByteController = setUpByteController;

  function readableByteStreamControllerCallPullIfNeeded(controller) {
    if (!readableByteStreamControllerShouldCallPull(controller)) return;
    const record = slots.get(controller);
    if (record.pulling) {
      record.pullAgain = true;
      return;
    }
    record.pulling = true;
    uponPromise(record.pullAlgorithm(controller), function () {
      record.pulling = false;
      if (record.pullAgain) {
        record.pullAgain = false;
        readableByteStreamControllerCallPullIfNeeded(controller);
      }
    }, function (error) {
      readableByteStreamControllerError(controller, error);
    });
  }
  function readableByteStreamControllerShouldCallPull(controller) {
    const record = slots.get(controller);
    const stream = record.stream;
    if (slots.get(stream).state !== "readable") return false;
    if (record.closeRequested) return false;
    if (!record.started) return false;
    if (readableStreamHasDefaultReader(stream) && readableStreamGetNumReadRequests(stream) > 0) return true;
    if (readableStreamHasBYOBReader(stream) && readableStreamGetNumReadIntoRequests(stream) > 0) return true;
    return readableByteStreamControllerGetDesiredSize(controller) > 0;
  }
  function readableByteStreamControllerClearAlgorithms(controller) {
    const record = slots.get(controller);
    record.pullAlgorithm = undefined;
    record.cancelAlgorithm = undefined;
  }
  function readableByteStreamControllerClearPendingPullIntos(controller) {
    readableByteStreamControllerInvalidateBYOBRequest(controller);
    slots.get(controller).pendingPullIntos = [];
  }
  function readableByteStreamControllerClose(controller) {
    const record = slots.get(controller);
    const stream = record.stream;
    if (record.closeRequested || slots.get(stream).state !== "readable") return;
    if (record.queueTotalSize > 0) {
      record.closeRequested = true;
      return;
    }
    if (record.pendingPullIntos.length > 0) {
      const first = record.pendingPullIntos[0];
      if (first.bytesFilled % first.elementSize !== 0) {
        const error = new TypeError("The stream closed with a partial element filled.");
        readableByteStreamControllerError(controller, error);
        throw error;
      }
    }
    readableByteStreamControllerClearAlgorithms(controller);
    readableStreamClose(stream);
  }
  function readableByteStreamControllerCommitPullIntoDescriptor(stream, descriptor) {
    let done = false;
    if (slots.get(stream).state === "closed") done = true;
    const filledView = readableByteStreamControllerConvertPullIntoDescriptor(descriptor);
    if (descriptor.readerType === "default") readableStreamFulfillReadRequest(stream, filledView, done);
    else readableStreamFulfillReadIntoRequest(stream, filledView, done);
  }
  function readableByteStreamControllerConvertPullIntoDescriptor(descriptor) {
    const bytesFilled = descriptor.bytesFilled;
    const size = descriptor.elementSize;
    const buffer = transferArrayBuffer(descriptor.buffer);
    return new descriptor.viewConstructor(buffer, descriptor.byteOffset, bytesFilled / size);
  }
  function readableByteStreamControllerEnqueue(controller, chunk) {
    const record = slots.get(controller);
    const stream = record.stream;
    if (record.closeRequested || slots.get(stream).state !== "readable") return;
    const buffer = chunk.buffer;
    const byteOffset = chunk.byteOffset;
    const byteLength = chunk.byteLength;
    if (isDetached(buffer)) throw new TypeError("The chunk's buffer is detached.");
    const transferredBuffer = transferArrayBuffer(buffer);
    if (record.pendingPullIntos.length > 0) {
      const first = record.pendingPullIntos[0];
      if (isDetached(first.buffer)) throw new TypeError("The pending read's buffer is detached.");
      readableByteStreamControllerInvalidateBYOBRequest(controller);
      first.buffer = transferArrayBuffer(first.buffer);
      if (first.readerType === "none") readableByteStreamControllerEnqueueDetachedPullIntoToQueue(controller, first);
    }
    if (readableStreamHasDefaultReader(stream)) {
      readableByteStreamControllerProcessReadRequestsUsingQueue(controller);
      if (readableStreamGetNumReadRequests(stream) === 0) {
        readableByteStreamControllerEnqueueChunkToQueue(controller, transferredBuffer, byteOffset, byteLength);
      } else {
        if (record.pendingPullIntos.length > 0) readableByteStreamControllerShiftPendingPullInto(controller);
        const transferredView = new Uint8Array(transferredBuffer, byteOffset, byteLength);
        readableStreamFulfillReadRequest(stream, transferredView, false);
      }
    } else if (readableStreamHasBYOBReader(stream)) {
      readableByteStreamControllerEnqueueChunkToQueue(controller, transferredBuffer, byteOffset, byteLength);
      const filled = readableByteStreamControllerProcessPullIntoDescriptorsUsingQueue(controller);
      for (const descriptor of filled) readableByteStreamControllerCommitPullIntoDescriptor(stream, descriptor);
    } else {
      readableByteStreamControllerEnqueueChunkToQueue(controller, transferredBuffer, byteOffset, byteLength);
    }
    readableByteStreamControllerCallPullIfNeeded(controller);
  }
  function readableByteStreamControllerEnqueueChunkToQueue(controller, buffer, byteOffset, byteLength) {
    const record = slots.get(controller);
    record.queue.push({ buffer: buffer, byteOffset: byteOffset, byteLength: byteLength });
    record.queueTotalSize += byteLength;
  }
  function readableByteStreamControllerEnqueueClonedChunkToQueue(controller, buffer, byteOffset, byteLength) {
    let clone;
    try {
      clone = buffer.slice(byteOffset, byteOffset + byteLength);
    } catch (error) {
      readableByteStreamControllerError(controller, error);
      throw error;
    }
    readableByteStreamControllerEnqueueChunkToQueue(controller, clone, 0, byteLength);
  }
  function readableByteStreamControllerEnqueueDetachedPullIntoToQueue(controller, descriptor) {
    if (descriptor.bytesFilled > 0)
      readableByteStreamControllerEnqueueClonedChunkToQueue(controller, descriptor.buffer, descriptor.byteOffset,
        descriptor.bytesFilled);
    readableByteStreamControllerShiftPendingPullInto(controller);
  }
  function readableByteStreamControllerFillPullIntoDescriptorFromQueue(controller, descriptor) {
    const record = slots.get(controller);
    const maxBytesToCopy = Math.min(record.queueTotalSize, descriptor.byteLength - descriptor.bytesFilled);
    const maxBytesFilled = descriptor.bytesFilled + maxBytesToCopy;
    let totalBytesToCopyRemaining = maxBytesToCopy;
    let ready = false;
    const remainderBytes = maxBytesFilled % descriptor.elementSize;
    const maxAlignedBytes = maxBytesFilled - remainderBytes;
    if (maxAlignedBytes >= descriptor.minimumFill) {
      totalBytesToCopyRemaining = maxAlignedBytes - descriptor.bytesFilled;
      ready = true;
    }
    const queue = record.queue;
    while (totalBytesToCopyRemaining > 0) {
      const head = queue[0];
      const bytesToCopy = Math.min(totalBytesToCopyRemaining, head.byteLength);
      const destStart = descriptor.byteOffset + descriptor.bytesFilled;
      copyBytes(descriptor.buffer, destStart, head.buffer, head.byteOffset, bytesToCopy);
      if (head.byteLength === bytesToCopy) {
        queue.shift();
      } else {
        head.byteOffset += bytesToCopy;
        head.byteLength -= bytesToCopy;
      }
      record.queueTotalSize -= bytesToCopy;
      readableByteStreamControllerFillHeadPullIntoDescriptor(controller, bytesToCopy, descriptor);
      totalBytesToCopyRemaining -= bytesToCopy;
    }
    return ready;
  }
  function readableByteStreamControllerFillReadRequestFromQueue(controller, request) {
    const record = slots.get(controller);
    const entry = record.queue.shift();
    record.queueTotalSize -= entry.byteLength;
    readableByteStreamControllerHandleQueueDrain(controller);
    request.chunkSteps(new Uint8Array(entry.buffer, entry.byteOffset, entry.byteLength));
  }
  function readableByteStreamControllerGetBYOBRequest(controller) {
    const record = slots.get(controller);
    if (record.byobRequest === null && record.pendingPullIntos.length > 0) {
      const first = record.pendingPullIntos[0];
      const view = new Uint8Array(first.buffer, first.byteOffset + first.bytesFilled,
        first.byteLength - first.bytesFilled);
      const request = Object.create(ReadableStreamBYOBRequest.prototype);
      slots.set(request, { kind: "ReadableStreamBYOBRequest", controller: controller, view: view });
      record.byobRequest = request;
    }
    return record.byobRequest;
  }
  function readableByteStreamControllerGetDesiredSize(controller) {
    const record = slots.get(controller);
    const state = slots.get(record.stream).state;
    if (state === "errored") return null;
    if (state === "closed") return 0;
    return record.strategyHWM - record.queueTotalSize;
  }
  function readableByteStreamControllerHandleQueueDrain(controller) {
    const record = slots.get(controller);
    if (record.queueTotalSize === 0 && record.closeRequested) {
      readableByteStreamControllerClearAlgorithms(controller);
      readableStreamClose(record.stream);
    } else {
      readableByteStreamControllerCallPullIfNeeded(controller);
    }
  }
  function readableByteStreamControllerInvalidateBYOBRequest(controller) {
    const record = slots.get(controller);
    if (record.byobRequest === null) return;
    const requestRecord = slots.get(record.byobRequest);
    requestRecord.controller = undefined;
    requestRecord.view = null;
    record.byobRequest = null;
  }
  function readableByteStreamControllerProcessPullIntoDescriptorsUsingQueue(controller) {
    const record = slots.get(controller);
    const filled = [];
    while (record.pendingPullIntos.length > 0) {
      if (record.queueTotalSize === 0) break;
      const descriptor = record.pendingPullIntos[0];
      if (readableByteStreamControllerFillPullIntoDescriptorFromQueue(controller, descriptor)) {
        readableByteStreamControllerShiftPendingPullInto(controller);
        filled.push(descriptor);
      }
    }
    return filled;
  }
  function readableByteStreamControllerProcessReadRequestsUsingQueue(controller) {
    const record = slots.get(controller);
    const reader = slots.get(record.stream).reader;
    const readerRecord = slots.get(reader);
    while (readerRecord.readRequests.length > 0) {
      if (record.queueTotalSize === 0) return;
      const request = readerRecord.readRequests.shift();
      readableByteStreamControllerFillReadRequestFromQueue(controller, request);
    }
  }
  function readableByteStreamControllerPullInto(controller, view, min, request) {
    const record = slots.get(controller);
    const stream = record.stream;
    let size = 1;
    let viewConstructor = DataView;
    if (!(view instanceof DataView)) {
      size = view.BYTES_PER_ELEMENT;
      viewConstructor = view.constructor;
    }
    const minimumFill = min * size;
    const byteOffset = view.byteOffset;
    const byteLength = view.byteLength;
    let buffer;
    try {
      buffer = transferArrayBuffer(view.buffer);
    } catch (error) {
      request.errorSteps(error);
      return;
    }
    const descriptor = { buffer: buffer, bufferByteLength: buffer.byteLength, byteOffset: byteOffset,
      byteLength: byteLength, bytesFilled: 0, minimumFill: minimumFill, elementSize: size,
      viewConstructor: viewConstructor, readerType: "byob" };
    if (record.pendingPullIntos.length > 0) {
      record.pendingPullIntos.push(descriptor);
      readableStreamAddReadIntoRequest(stream, request);
      return;
    }
    if (slots.get(stream).state === "closed") {
      const emptyView = new viewConstructor(descriptor.buffer, descriptor.byteOffset, 0);
      request.closeSteps(emptyView);
      return;
    }
    if (record.queueTotalSize > 0) {
      if (readableByteStreamControllerFillPullIntoDescriptorFromQueue(controller, descriptor)) {
        const filledView = readableByteStreamControllerConvertPullIntoDescriptor(descriptor);
        readableByteStreamControllerHandleQueueDrain(controller);
        request.chunkSteps(filledView);
        return;
      }
      if (record.closeRequested) {
        const error = new TypeError("The stream is closing.");
        readableByteStreamControllerError(controller, error);
        request.errorSteps(error);
        return;
      }
    }
    record.pendingPullIntos.push(descriptor);
    readableStreamAddReadIntoRequest(stream, request);
    readableByteStreamControllerCallPullIfNeeded(controller);
  }
  function readableByteStreamControllerRespond(controller, bytesWritten) {
    const record = slots.get(controller);
    const first = record.pendingPullIntos[0];
    const state = slots.get(record.stream).state;
    if (state === "closed") {
      if (bytesWritten !== 0) throw new TypeError("A closed stream can only respond with 0 bytes.");
    } else {
      if (bytesWritten === 0) throw new TypeError("A readable stream cannot respond with 0 bytes.");
      if (first.bytesFilled + bytesWritten > first.byteLength) throw new RangeError("bytesWritten is too large.");
    }
    first.buffer = transferArrayBuffer(first.buffer);
    readableByteStreamControllerRespondInternal(controller, bytesWritten);
  }
  function readableByteStreamControllerRespondInClosedState(controller, first) {
    const record = slots.get(controller);
    if (first.readerType === "none") readableByteStreamControllerShiftPendingPullInto(controller);
    const stream = record.stream;
    if (readableStreamHasBYOBReader(stream)) {
      const filled = [];
      while (filled.length < readableStreamGetNumReadIntoRequests(stream))
        filled.push(readableByteStreamControllerShiftPendingPullInto(controller));
      for (const descriptor of filled) readableByteStreamControllerCommitPullIntoDescriptor(stream, descriptor);
    }
  }
  function readableByteStreamControllerRespondInReadableState(controller, bytesWritten, descriptor) {
    readableByteStreamControllerFillHeadPullIntoDescriptor(controller, bytesWritten, descriptor);
    if (descriptor.readerType === "none") {
      readableByteStreamControllerEnqueueDetachedPullIntoToQueue(controller, descriptor);
      const filled = readableByteStreamControllerProcessPullIntoDescriptorsUsingQueue(controller);
      for (const item of filled) readableByteStreamControllerCommitPullIntoDescriptor(slots.get(controller).stream, item);
      return;
    }
    if (descriptor.bytesFilled < descriptor.minimumFill) return;
    readableByteStreamControllerShiftPendingPullInto(controller);
    const remainderSize = descriptor.bytesFilled % descriptor.elementSize;
    if (remainderSize > 0) {
      const end = descriptor.byteOffset + descriptor.bytesFilled;
      readableByteStreamControllerEnqueueClonedChunkToQueue(controller, descriptor.buffer, end - remainderSize,
        remainderSize);
    }
    descriptor.bytesFilled -= remainderSize;
    const stream = slots.get(controller).stream;
    const filled = readableByteStreamControllerProcessPullIntoDescriptorsUsingQueue(controller);
    readableByteStreamControllerCommitPullIntoDescriptor(stream, descriptor);
    for (const item of filled) readableByteStreamControllerCommitPullIntoDescriptor(stream, item);
  }
  function readableByteStreamControllerRespondInternal(controller, bytesWritten) {
    const record = slots.get(controller);
    const first = record.pendingPullIntos[0];
    readableByteStreamControllerInvalidateBYOBRequest(controller);
    if (slots.get(record.stream).state === "closed") readableByteStreamControllerRespondInClosedState(controller, first);
    else readableByteStreamControllerRespondInReadableState(controller, bytesWritten, first);
    readableByteStreamControllerCallPullIfNeeded(controller);
  }
  function readableByteStreamControllerRespondWithNewView(controller, view) {
    const record = slots.get(controller);
    const first = record.pendingPullIntos[0];
    const state = slots.get(record.stream).state;
    if (state === "closed") {
      if (view.byteLength !== 0) throw new TypeError("A closed stream can only respond with an empty view.");
    } else if (view.byteLength === 0) {
      throw new TypeError("A readable stream cannot respond with an empty view.");
    }
    if (first.byteOffset + first.bytesFilled !== view.byteOffset)
      throw new RangeError("The view does not start where the request's does.");
    if (first.bufferByteLength !== view.buffer.byteLength)
      throw new RangeError("The view's buffer is not the request's size.");
    if (first.bytesFilled + view.byteLength > first.byteLength) throw new RangeError("The view is too large.");
    const viewByteLength = view.byteLength;
    first.buffer = transferArrayBuffer(view.buffer);
    readableByteStreamControllerRespondInternal(controller, viewByteLength);
  }
  function readableByteStreamControllerShiftPendingPullInto(controller) {
    return slots.get(controller).pendingPullIntos.shift();
  }
  function readableByteStreamControllerFillHeadPullIntoDescriptor(controller, size, descriptor) {
    descriptor.bytesFilled += size;
  }
  function readableByteStreamControllerError(controller, error) {
    const record = slots.get(controller);
    const stream = record.stream;
    if (slots.get(stream).state !== "readable") return;
    readableByteStreamControllerClearPendingPullIntos(controller);
    resetQueue(record);
    readableByteStreamControllerClearAlgorithms(controller);
    readableStreamError(stream, error);
  }
  Object.assign(streams, {
    readableByteStreamControllerClose: readableByteStreamControllerClose,
    readableByteStreamControllerEnqueue: readableByteStreamControllerEnqueue,
    readableByteStreamControllerError: readableByteStreamControllerError,
    readableByteStreamControllerGetBYOBRequest: readableByteStreamControllerGetBYOBRequest,
    readableByteStreamControllerRespond: readableByteStreamControllerRespond,
    readableByteStreamControllerRespondWithNewView: readableByteStreamControllerRespondWithNewView,
    acquireReadableStreamBYOBReader: acquireReadableStreamBYOBReader,
    readableStreamBYOBReaderRead: readableStreamBYOBReaderRead,
    readableStreamBYOBReaderRelease: readableStreamBYOBReaderRelease
  });

  // ---- Creating streams ----

  function createReadableStream(startAlgorithm, pullAlgorithm, cancelAlgorithm, highWaterMark, sizeAlgorithm) {
    const stream = Object.create(ReadableStream.prototype);
    initializeReadableStream(stream);
    setUpReadableStreamDefaultController(stream, startAlgorithm, pullAlgorithm, cancelAlgorithm,
      highWaterMark === undefined ? 1 : highWaterMark, sizeAlgorithm === undefined ? function () { return 1; } :
        sizeAlgorithm);
    return stream;
  }
  function createReadableByteStream(startAlgorithm, pullAlgorithm, cancelAlgorithm) {
    const stream = Object.create(ReadableStream.prototype);
    initializeReadableStream(stream);
    setUpByteController(stream, startAlgorithm, pullAlgorithm, cancelAlgorithm, 0, undefined);
    return stream;
  }
  streams.createReadableStream = createReadableStream;
  streams.createReadableByteStream = createReadableByteStream;

  // ---- tee ----

  function readableStreamTee(stream, cloneForBranch2) {
    if (has(slots.get(stream).controller, "ReadableByteStreamController"))
      return readableByteStreamTee(stream);
    return readableStreamDefaultTee(stream, cloneForBranch2);
  }
  streams.readableStreamTee = readableStreamTee;

  function readableStreamDefaultTee(stream, cloneForBranch2) {
    const reader = acquireReadableStreamDefaultReader(stream);
    let reading = false, readAgain = false, canceled1 = false, canceled2 = false;
    let reason1, reason2, branch1, branch2;
    const cancelPromise = newPromise();
    function pullAlgorithm() {
      if (reading) {
        readAgain = true;
        return resolved(undefined);
      }
      reading = true;
      readableStreamDefaultReaderRead(reader, {
        chunkSteps: function (chunk) {
          queueMicrotask(function () {
            readAgain = false;
            const chunk1 = chunk;
            let chunk2 = chunk;
            if (!canceled2 && cloneForBranch2) {
              try {
                chunk2 = structuredClone(chunk);
              } catch (error) {
                readableStreamDefaultControllerError(slots.get(branch1).controller, error);
                readableStreamDefaultControllerError(slots.get(branch2).controller, error);
                cancelPromise.resolve(readableStreamCancel(stream, error));
                return;
              }
            }
            if (!canceled1) readableStreamDefaultControllerEnqueue(slots.get(branch1).controller, chunk1);
            if (!canceled2) readableStreamDefaultControllerEnqueue(slots.get(branch2).controller, chunk2);
            reading = false;
            if (readAgain) pullAlgorithm();
          });
        },
        closeSteps: function () {
          reading = false;
          if (!canceled1) readableStreamDefaultControllerClose(slots.get(branch1).controller);
          if (!canceled2) readableStreamDefaultControllerClose(slots.get(branch2).controller);
          if (!canceled1 || !canceled2) cancelPromise.resolve(undefined);
        },
        errorSteps: function () { reading = false; }
      });
      return resolved(undefined);
    }
    function cancel1Algorithm(reason) {
      canceled1 = true;
      reason1 = reason;
      if (canceled2) cancelPromise.resolve(readableStreamCancel(stream, [reason1, reason2]));
      return cancelPromise.promise;
    }
    function cancel2Algorithm(reason) {
      canceled2 = true;
      reason2 = reason;
      if (canceled1) cancelPromise.resolve(readableStreamCancel(stream, [reason1, reason2]));
      return cancelPromise.promise;
    }
    function startAlgorithm() {}
    branch1 = createReadableStream(startAlgorithm, pullAlgorithm, cancel1Algorithm);
    branch2 = createReadableStream(startAlgorithm, pullAlgorithm, cancel2Algorithm);
    uponPromise(slots.get(reader).closedPromise.promise, undefined, function (error) {
      readableStreamDefaultControllerError(slots.get(branch1).controller, error);
      readableStreamDefaultControllerError(slots.get(branch2).controller, error);
      if (!canceled1 || !canceled2) cancelPromise.resolve(undefined);
    });
    return [branch1, branch2];
  }

  function readableByteStreamTee(stream) {
    let reader = acquireReadableStreamDefaultReader(stream);
    let reading = false, readAgainForBranch1 = false, readAgainForBranch2 = false;
    let canceled1 = false, canceled2 = false, reason1, reason2, branch1, branch2;
    const cancelPromise = newPromise();
    function forwardReaderError(thisReader) {
      uponPromise(slots.get(thisReader).closedPromise.promise, undefined, function (error) {
        if (thisReader !== reader) return;
        readableByteStreamControllerError(slots.get(branch1).controller, error);
        readableByteStreamControllerError(slots.get(branch2).controller, error);
        if (!canceled1 || !canceled2) cancelPromise.resolve(undefined);
      });
    }
    function pullWithDefaultReader() {
      if (has(reader, "ReadableStreamBYOBReader")) {
        readableStreamBYOBReaderRelease(reader);
        reader = acquireReadableStreamDefaultReader(stream);
        forwardReaderError(reader);
      }
      readableStreamDefaultReaderRead(reader, {
        chunkSteps: function (chunk) {
          queueMicrotask(function () {
            readAgainForBranch1 = false;
            readAgainForBranch2 = false;
            const chunk1 = chunk;
            let chunk2 = chunk;
            if (!canceled1 && !canceled2) {
              try {
                chunk2 = cloneArrayBufferView(chunk);
              } catch (error) {
                readableByteStreamControllerError(slots.get(branch1).controller, error);
                readableByteStreamControllerError(slots.get(branch2).controller, error);
                cancelPromise.resolve(readableStreamCancel(stream, error));
                return;
              }
            }
            if (!canceled1) readableByteStreamControllerEnqueue(slots.get(branch1).controller, chunk1);
            if (!canceled2) readableByteStreamControllerEnqueue(slots.get(branch2).controller, chunk2);
            reading = false;
            if (readAgainForBranch1) pull1Algorithm();
            else if (readAgainForBranch2) pull2Algorithm();
          });
        },
        closeSteps: function () {
          reading = false;
          if (!canceled1) readableByteStreamControllerClose(slots.get(branch1).controller);
          if (!canceled2) readableByteStreamControllerClose(slots.get(branch2).controller);
          const request1 = readableByteStreamControllerGetBYOBRequest(slots.get(branch1).controller);
          if (request1 !== null) readableByteStreamControllerRespond(slots.get(branch1).controller, 0);
          const request2 = readableByteStreamControllerGetBYOBRequest(slots.get(branch2).controller);
          if (request2 !== null) readableByteStreamControllerRespond(slots.get(branch2).controller, 0);
          if (!canceled1 || !canceled2) cancelPromise.resolve(undefined);
        },
        errorSteps: function () { reading = false; }
      });
    }
    function pullWithBYOBReader(view, forBranch2) {
      if (has(reader, "ReadableStreamDefaultReader")) {
        readableStreamDefaultReaderRelease(reader);
        reader = acquireReadableStreamBYOBReader(stream);
        forwardReaderError(reader);
      }
      const byobBranch = forBranch2 ? branch2 : branch1;
      const otherBranch = forBranch2 ? branch1 : branch2;
      readableStreamBYOBReaderRead(reader, view, 1, {
        chunkSteps: function (chunk) {
          queueMicrotask(function () {
            readAgainForBranch1 = false;
            readAgainForBranch2 = false;
            const byobCanceled = forBranch2 ? canceled2 : canceled1;
            const otherCanceled = forBranch2 ? canceled1 : canceled2;
            if (!otherCanceled) {
              let clonedChunk;
              try {
                clonedChunk = cloneArrayBufferView(chunk);
              } catch (error) {
                readableByteStreamControllerError(slots.get(byobBranch).controller, error);
                readableByteStreamControllerError(slots.get(otherBranch).controller, error);
                cancelPromise.resolve(readableStreamCancel(stream, error));
                return;
              }
              if (!byobCanceled) readableByteStreamControllerRespondWithNewView(slots.get(byobBranch).controller, chunk);
              readableByteStreamControllerEnqueue(slots.get(otherBranch).controller, clonedChunk);
            } else if (!byobCanceled) {
              readableByteStreamControllerRespondWithNewView(slots.get(byobBranch).controller, chunk);
            }
            reading = false;
            if (readAgainForBranch1) pull1Algorithm();
            else if (readAgainForBranch2) pull2Algorithm();
          });
        },
        closeSteps: function (chunk) {
          reading = false;
          const byobCanceled = forBranch2 ? canceled2 : canceled1;
          const otherCanceled = forBranch2 ? canceled1 : canceled2;
          if (!byobCanceled) readableByteStreamControllerClose(slots.get(byobBranch).controller);
          if (!otherCanceled) readableByteStreamControllerClose(slots.get(otherBranch).controller);
          if (chunk !== undefined) {
            if (!byobCanceled) readableByteStreamControllerRespondWithNewView(slots.get(byobBranch).controller, chunk);
            if (!otherCanceled &&
              readableByteStreamControllerGetBYOBRequest(slots.get(otherBranch).controller) !== null)
              readableByteStreamControllerRespond(slots.get(otherBranch).controller, 0);
          }
          if (!byobCanceled || !otherCanceled) cancelPromise.resolve(undefined);
        },
        errorSteps: function () { reading = false; }
      });
    }
    function pull1Algorithm() {
      if (reading) {
        readAgainForBranch1 = true;
        return resolved(undefined);
      }
      reading = true;
      const request = readableByteStreamControllerGetBYOBRequest(slots.get(branch1).controller);
      if (request === null) pullWithDefaultReader();
      else pullWithBYOBReader(slots.get(request).view, false);
      return resolved(undefined);
    }
    function pull2Algorithm() {
      if (reading) {
        readAgainForBranch2 = true;
        return resolved(undefined);
      }
      reading = true;
      const request = readableByteStreamControllerGetBYOBRequest(slots.get(branch2).controller);
      if (request === null) pullWithDefaultReader();
      else pullWithBYOBReader(slots.get(request).view, true);
      return resolved(undefined);
    }
    function cancel1Algorithm(reason) {
      canceled1 = true;
      reason1 = reason;
      if (canceled2) cancelPromise.resolve(readableStreamCancel(stream, [reason1, reason2]));
      return cancelPromise.promise;
    }
    function cancel2Algorithm(reason) {
      canceled2 = true;
      reason2 = reason;
      if (canceled1) cancelPromise.resolve(readableStreamCancel(stream, [reason1, reason2]));
      return cancelPromise.promise;
    }
    function startAlgorithm() {}
    branch1 = createReadableByteStream(startAlgorithm, pull1Algorithm, cancel1Algorithm);
    branch2 = createReadableByteStream(startAlgorithm, pull2Algorithm, cancel2Algorithm);
    forwardReaderError(reader);
    return [branch1, branch2];
  }

  // ---- Async iteration and ReadableStream.from ----

  const AsyncIteratorPrototype = Object.getPrototypeOf(Object.getPrototypeOf(async function* () {}).prototype);
  const iteratorPrototype = Object.create(AsyncIteratorPrototype);
  const iteratorData = new WeakMap();
  function createAsyncIterator(stream, preventCancel) {
    const reader = acquireReadableStreamDefaultReader(stream);
    const iterator = Object.create(iteratorPrototype);
    iteratorData.set(iterator, { reader: reader, preventCancel: preventCancel, ongoing: null, finished: false });
    return iterator;
  }
  // The asynchronous iterator steps of Web IDL: next and return wait for
  // the one before them (the ongoing promise).
  function iteratorNextStep(data) {
    const reader = data.reader;
    if (slots.get(reader).stream === undefined) return rejected(new TypeError("The iterator's reader was released."));
    const promise = newPromise();
    readableStreamDefaultReaderRead(reader, {
      chunkSteps: function (chunk) { promise.resolve({ value: chunk, done: false }); },
      closeSteps: function () {
        readableStreamDefaultReaderRelease(reader);
        promise.resolve({ value: undefined, done: true });
      },
      errorSteps: function (error) {
        readableStreamDefaultReaderRelease(reader);
        promise.reject(error);
      }
    });
    return promise.promise;
  }
  function iteratorReturnStep(data, value) {
    const reader = data.reader;
    if (slots.get(reader).stream === undefined) return resolved(undefined);
    if (!data.preventCancel) {
      const result = readableStreamReaderGenericCancel(reader, value);
      readableStreamDefaultReaderRelease(reader);
      return result;
    }
    readableStreamDefaultReaderRelease(reader);
    return resolved(undefined);
  }
  const iteratorMethods = {
    next() {
      const data = iteratorData.get(this);
      if (data === undefined) return rejected(new TypeError("Illegal invocation"));
      const nextSteps = function () {
        if (data.finished) return resolved({ value: undefined, done: true });
        return thenOf(iteratorNextStep(data), function (result) {
          data.ongoing = null;
          if (result.done) {
            data.finished = true;
            return { value: undefined, done: true };
          }
          return result;
        }, function (reason) {
          data.ongoing = null;
          data.finished = true;
          throw reason;
        });
      };
      data.ongoing = data.ongoing === null ? nextSteps() : thenOf(data.ongoing, nextSteps, nextSteps);
      return data.ongoing;
    },
    return(value) {
      const data = iteratorData.get(this);
      if (data === undefined) return rejected(new TypeError("Illegal invocation"));
      const returnSteps = function () {
        if (data.finished) return resolved(undefined);
        data.finished = true;
        return iteratorReturnStep(data, value);
      };
      data.ongoing = data.ongoing === null ? returnSteps() : thenOf(data.ongoing, returnSteps, returnSteps);
      return thenOf(data.ongoing, function () { return { value: value, done: true }; });
    }
  };
  Object.defineProperties(iteratorPrototype, {
    next: { value: iteratorMethods.next, writable: true, configurable: true, enumerable: true },
    return: { value: iteratorMethods.return, writable: true, configurable: true, enumerable: true },
    [Symbol.toStringTag]: { value: "ReadableStream AsyncIterator", configurable: true }
  });

  function readableStreamFromIterable(asyncIterable) {
    if (asyncIterable === null || (typeof asyncIterable !== "object" && typeof asyncIterable !== "function"))
      throw new TypeError("Failed to execute 'from' on 'ReadableStream': the argument is not iterable.");
    let method = asyncIterable[Symbol.asyncIterator];
    let iteratorRecord;
    if (method === undefined || method === null) {
      const syncMethod = asyncIterable[Symbol.iterator];
      if (typeof syncMethod !== "function")
        throw new TypeError("Failed to execute 'from' on 'ReadableStream': the argument is not iterable.");
      const syncIterator = reflectApply(syncMethod, asyncIterable, []);
      if (syncIterator === null || (typeof syncIterator !== "object" && typeof syncIterator !== "function"))
        throw new TypeError("The iterator is not an object.");
      const syncNext = syncIterator.next;
      iteratorRecord = {
        next: function () {
          const result = reflectApply(syncNext, syncIterator, []);
          if (result === null || typeof result !== "object") throw new TypeError("The iterator result is not an object.");
          return thenOf(resolved(result.value), function (value) { return { value: value, done: Boolean(result.done) }; });
        },
        return: function (value) {
          const returnMethod = syncIterator.return;
          if (returnMethod === undefined || returnMethod === null) return undefined;
          return reflectApply(returnMethod, syncIterator, [value]);
        }
      };
    } else {
      if (typeof method !== "function")
        throw new TypeError("Failed to execute 'from' on 'ReadableStream': Symbol.asyncIterator is not a function.");
      const iterator = reflectApply(method, asyncIterable, []);
      if (iterator === null || (typeof iterator !== "object" && typeof iterator !== "function")) throw new TypeError("The iterator is not an object.");
      const next = iterator.next;
      iteratorRecord = {
        next: function () { return reflectApply(next, iterator, []); },
        return: function (value) {
          const returnMethod = iterator.return;
          if (returnMethod === undefined || returnMethod === null) return undefined;
          return reflectApply(returnMethod, iterator, [value]);
        },
        async: true
      };
    }
    let stream;
    function pullAlgorithm() {
      let nextResult;
      try {
        nextResult = iteratorRecord.next();
      } catch (error) {
        return rejected(error);
      }
      return thenOf(resolved(nextResult), function (result) {
        if (result === null || typeof result !== "object") throw new TypeError("The iterator result is not an object.");
        if (result.done) readableStreamDefaultControllerClose(slots.get(stream).controller);
        else readableStreamDefaultControllerEnqueue(slots.get(stream).controller, result.value);
      });
    }
    function cancelAlgorithm(reason) {
      let returnResult;
      try {
        returnResult = iteratorRecord.return(reason);
      } catch (error) {
        return rejected(error);
      }
      if (returnResult === undefined) return resolved(undefined);
      return thenOf(resolved(returnResult), function (result) {
        if (result === null || typeof result !== "object") throw new TypeError("The iterator result is not an object.");
        return undefined;
      });
    }
    stream = createReadableStream(function () {}, pullAlgorithm, cancelAlgorithm, 0);
    return stream;
  }

  // ---- Queuing strategies ----

  function makeQueuingStrategy(name, measure) {
    const highWaterMarks = new WeakMap();
    const sizeFunction = measure;
    const strategyClass = class {
      constructor(init) {
        if (arguments.length < 1)
          throw new TypeError("Failed to construct '" + name + "': 1 argument required.");
        if (init === null || (typeof init !== "object" && typeof init !== "function"))
          throw new TypeError("Failed to construct '" + name + "': The argument is not a dictionary.");
        if (init.highWaterMark === undefined)
          throw new TypeError("Failed to construct '" + name + "': highWaterMark is required.");
        highWaterMarks.set(this, Number(init.highWaterMark));
      }
      get highWaterMark() {
        if (!highWaterMarks.has(this)) throw new TypeError("Illegal invocation");
        return highWaterMarks.get(this);
      }
      get size() {
        if (!highWaterMarks.has(this)) throw new TypeError("Illegal invocation");
        return sizeFunction;
      }
    };
    Object.defineProperty(strategyClass, "name", { value: name, configurable: true });
    internal.finishInterface(strategyClass, name);
  }
  makeQueuingStrategy("ByteLengthQueuingStrategy", { size(chunk) { return chunk.byteLength; } }.size);
  makeQueuingStrategy("CountQueuingStrategy", { size() { return 1; } }.size);

  // ---- For the other platform scripts ----

  internal.streamIsDisturbed = function (stream) { return slotsOf(stream, "ReadableStream").disturbed; };
  internal.streamIsLocked = function (stream) { return isReadableStreamLocked(checkStream(stream)); };
  internal.isReadableStream = function (value) { return has(value, "ReadableStream"); };
  void elementSize;
  void canTransfer;
})
