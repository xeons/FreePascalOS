// Streams Standard, part two: writable streams - WritableStream,
// WritableStreamDefaultWriter, WritableStreamDefaultController - and
// piping (ReadableStream's pipeTo and pipeThrough). The abstract
// operations follow the standard's names.
(function (natives, global, internal) {
  "use strict";
  const streams = internal.streams;
  const slots = streams.slots, has = streams.has, slotsOf = streams.slotsOf;
  const newPromise = streams.newPromise, resolved = streams.resolved, rejected = streams.rejected;
  const markHandled = streams.markHandled, deferred = streams.deferred, deferredRejected = streams.deferredRejected;
  const deferredResolved = streams.deferredResolved, promiseCall = streams.promiseCall;
  const uponPromise = streams.uponPromise, thenOf = streams.thenOf, reflectApply = streams.reflectApply;
  const closeSentinel = {};

  // ---- WritableStream ----

  function initializeWritableStream(stream) {
    const record = { kind: "WritableStream", state: "writable", storedError: undefined, writer: undefined,
      controller: undefined, inFlightWriteRequest: undefined, closeRequest: undefined,
      inFlightCloseRequest: undefined, pendingAbortRequest: undefined, writeRequests: [], backpressure: false };
    slots.set(stream, record);
    return record;
  }
  function isWritableStreamLocked(stream) { return slots.get(stream).writer !== undefined; }

  class WritableStream {
    constructor(underlyingSink, strategy) {
      const context = "Failed to construct 'WritableStream'";
      const sink = underlyingSink === undefined ? null : underlyingSink;
      if (underlyingSink === null || (sink !== null && typeof sink !== "object" && typeof sink !== "function"))
        throw new TypeError(context + ": the underlying sink is not an object.");
      const strategyRecord = streams.strategyOf(strategy, context);
      const dictionary = sink === null ? {} : sink;
      const abort = streams.memberFunction(dictionary, "abort", context);
      const close = streams.memberFunction(dictionary, "close", context);
      const start = streams.memberFunction(dictionary, "start", context);
      const type = dictionary.type;
      const write = streams.memberFunction(dictionary, "write", context);
      if (type !== undefined) throw new RangeError(context + ": Invalid type is specified.");
      initializeWritableStream(this);
      const sizeAlgorithm = streams.extractSizeAlgorithm(strategyRecord);
      const highWaterMark = streams.extractHighWaterMark(strategyRecord, 1);
      const controller = Object.create(WritableStreamDefaultController.prototype);
      setUpWritableStreamDefaultController(this, controller,
        function () { return start === undefined ? undefined : reflectApply(start, sink, [controller]); },
        function (chunk) { return promiseCall(write, sink, [chunk, controller]); },
        function () { return promiseCall(close, sink, []); },
        function (reason) { return promiseCall(abort, sink, [reason]); },
        highWaterMark, sizeAlgorithm);
    }
    get locked() { return isWritableStreamLocked(checkStream(this)); }
    abort(reason) {
      if (!has(this, "WritableStream")) return rejected(new TypeError("Illegal invocation"));
      if (isWritableStreamLocked(this)) return rejected(new TypeError("Cannot abort a locked stream."));
      return writableStreamAbort(this, reason);
    }
    close() {
      if (!has(this, "WritableStream")) return rejected(new TypeError("Illegal invocation"));
      if (isWritableStreamLocked(this)) return rejected(new TypeError("Cannot close a locked stream."));
      if (writableStreamCloseQueuedOrInFlight(this)) return rejected(new TypeError("The stream is already closing."));
      return writableStreamClose(this);
    }
    getWriter() {
      return acquireWritableStreamDefaultWriter(checkStream(this));
    }
  }
  function checkStream(object) {
    slotsOf(object, "WritableStream");
    return object;
  }
  internal.finishInterface(WritableStream, "WritableStream");

  function writableStreamAbort(stream, reason) {
    const record = slots.get(stream);
    if (record.state === "closed" || record.state === "errored") return resolved(undefined);
    slots.get(record.controller).abortController.abort(reason);
    const state = record.state;
    if (state === "closed" || state === "errored") return resolved(undefined);
    if (record.pendingAbortRequest !== undefined) return record.pendingAbortRequest.promise.promise;
    let wasAlreadyErroring = false;
    if (state === "erroring") {
      wasAlreadyErroring = true;
      reason = undefined;
    }
    const promise = newPromise();
    record.pendingAbortRequest = { promise: promise, reason: reason, wasAlreadyErroring: wasAlreadyErroring };
    if (!wasAlreadyErroring) writableStreamStartErroring(stream, reason);
    return promise.promise;
  }
  function writableStreamClose(stream) {
    const record = slots.get(stream);
    const state = record.state;
    if (state === "closed" || state === "errored")
      return rejected(new TypeError("The stream is closed or errored."));
    const promise = newPromise();
    record.closeRequest = promise;
    const writer = record.writer;
    if (writer !== undefined && record.backpressure && state === "writable") slots.get(writer).readyPromise.resolve(undefined);
    writableStreamDefaultControllerClose(record.controller);
    return promise.promise;
  }
  function writableStreamAddWriteRequest(stream) {
    const promise = newPromise();
    slots.get(stream).writeRequests.push(promise);
    return promise.promise;
  }
  function writableStreamDealWithRejection(stream, error) {
    if (slots.get(stream).state === "writable") {
      writableStreamStartErroring(stream, error);
      return;
    }
    writableStreamFinishErroring(stream);
  }
  function writableStreamStartErroring(stream, reason) {
    const record = slots.get(stream);
    const controller = record.controller;
    record.state = "erroring";
    record.storedError = reason;
    if (record.writer !== undefined) writableStreamDefaultWriterEnsureReadyPromiseRejected(record.writer, reason);
    if (!writableStreamHasOperationMarkedInFlight(stream) && slots.get(controller).started)
      writableStreamFinishErroring(stream);
  }
  function writableStreamFinishErroring(stream) {
    const record = slots.get(stream);
    record.state = "errored";
    streams.resetQueue(slots.get(record.controller));
    const storedError = record.storedError;
    const requests = record.writeRequests;
    record.writeRequests = [];
    for (const request of requests) request.reject(storedError);
    if (record.pendingAbortRequest === undefined) {
      writableStreamRejectCloseAndClosedPromiseIfNeeded(stream);
      return;
    }
    const abortRequest = record.pendingAbortRequest;
    record.pendingAbortRequest = undefined;
    if (abortRequest.wasAlreadyErroring) {
      abortRequest.promise.reject(storedError);
      writableStreamRejectCloseAndClosedPromiseIfNeeded(stream);
      return;
    }
    const controllerRecord = slots.get(record.controller);
    const result = controllerRecord.abortAlgorithm(abortRequest.reason);
    writableStreamDefaultControllerClearAlgorithms(record.controller);
    uponPromise(result, function () {
      abortRequest.promise.resolve(undefined);
      writableStreamRejectCloseAndClosedPromiseIfNeeded(stream);
    }, function (reason) {
      abortRequest.promise.reject(reason);
      writableStreamRejectCloseAndClosedPromiseIfNeeded(stream);
    });
  }
  function writableStreamFinishInFlightWrite(stream) {
    const record = slots.get(stream);
    record.inFlightWriteRequest.resolve(undefined);
    record.inFlightWriteRequest = undefined;
  }
  function writableStreamFinishInFlightWriteWithError(stream, error) {
    const record = slots.get(stream);
    record.inFlightWriteRequest.reject(error);
    record.inFlightWriteRequest = undefined;
    writableStreamDealWithRejection(stream, error);
  }
  function writableStreamFinishInFlightClose(stream) {
    const record = slots.get(stream);
    record.inFlightCloseRequest.resolve(undefined);
    record.inFlightCloseRequest = undefined;
    if (record.state === "erroring") {
      record.storedError = undefined;
      if (record.pendingAbortRequest !== undefined) {
        record.pendingAbortRequest.promise.resolve(undefined);
        record.pendingAbortRequest = undefined;
      }
    }
    record.state = "closed";
    if (record.writer !== undefined) slots.get(record.writer).closedPromise.resolve(undefined);
  }
  function writableStreamFinishInFlightCloseWithError(stream, error) {
    const record = slots.get(stream);
    record.inFlightCloseRequest.reject(error);
    record.inFlightCloseRequest = undefined;
    if (record.pendingAbortRequest !== undefined) {
      record.pendingAbortRequest.promise.reject(error);
      record.pendingAbortRequest = undefined;
    }
    writableStreamDealWithRejection(stream, error);
  }
  function writableStreamCloseQueuedOrInFlight(stream) {
    const record = slots.get(stream);
    return record.closeRequest !== undefined || record.inFlightCloseRequest !== undefined;
  }
  function writableStreamHasOperationMarkedInFlight(stream) {
    const record = slots.get(stream);
    return record.inFlightWriteRequest !== undefined || record.inFlightCloseRequest !== undefined;
  }
  function writableStreamRejectCloseAndClosedPromiseIfNeeded(stream) {
    const record = slots.get(stream);
    if (record.closeRequest !== undefined) {
      record.closeRequest.reject(record.storedError);
      record.closeRequest = undefined;
    }
    if (record.writer !== undefined) {
      const writerRecord = slots.get(record.writer);
      writerRecord.closedPromise.reject(record.storedError);
      markHandled(writerRecord.closedPromise.promise);
    }
  }
  function writableStreamUpdateBackpressure(stream, backpressure) {
    const record = slots.get(stream);
    if (record.writer !== undefined && backpressure !== record.backpressure) {
      const writerRecord = slots.get(record.writer);
      if (backpressure) writerRecord.readyPromise = deferred();
      else writerRecord.readyPromise.resolve(undefined);
    }
    record.backpressure = backpressure;
  }

  // ---- WritableStreamDefaultWriter ----

  class WritableStreamDefaultWriter {
    constructor(stream) {
      if (!has(stream, "WritableStream"))
        throw new TypeError("Failed to construct 'WritableStreamDefaultWriter': parameter 1 is not of type " +
          "'WritableStream'.");
      setUpWritableStreamDefaultWriter(this, stream);
    }
    get closed() {
      if (!has(this, "WritableStreamDefaultWriter")) return rejected(new TypeError("Illegal invocation"));
      return slots.get(this).closedPromise.promise;
    }
    get desiredSize() {
      const record = slotsOf(this, "WritableStreamDefaultWriter");
      if (record.stream === undefined) throw new TypeError("The writer has no stream.");
      return writableStreamDefaultWriterGetDesiredSize(this);
    }
    get ready() {
      if (!has(this, "WritableStreamDefaultWriter")) return rejected(new TypeError("Illegal invocation"));
      return slots.get(this).readyPromise.promise;
    }
    abort(reason) {
      if (!has(this, "WritableStreamDefaultWriter")) return rejected(new TypeError("Illegal invocation"));
      const record = slots.get(this);
      if (record.stream === undefined) return rejected(new TypeError("The writer has no stream."));
      return writableStreamAbort(record.stream, reason);
    }
    close() {
      if (!has(this, "WritableStreamDefaultWriter")) return rejected(new TypeError("Illegal invocation"));
      const stream = slots.get(this).stream;
      if (stream === undefined) return rejected(new TypeError("The writer has no stream."));
      if (writableStreamCloseQueuedOrInFlight(stream)) return rejected(new TypeError("The stream is already closing."));
      return writableStreamClose(stream);
    }
    releaseLock() {
      const record = slotsOf(this, "WritableStreamDefaultWriter");
      if (record.stream === undefined) return;
      writableStreamDefaultWriterRelease(this);
    }
    write(chunk) {
      if (!has(this, "WritableStreamDefaultWriter")) return rejected(new TypeError("Illegal invocation"));
      if (slots.get(this).stream === undefined) return rejected(new TypeError("The writer has no stream."));
      return writableStreamDefaultWriterWrite(this, chunk);
    }
  }
  internal.finishInterface(WritableStreamDefaultWriter, "WritableStreamDefaultWriter");

  function setUpWritableStreamDefaultWriter(writer, stream) {
    if (isWritableStreamLocked(stream)) throw new TypeError("The stream is locked to a writer.");
    const streamRecord = slots.get(stream);
    const record = { kind: "WritableStreamDefaultWriter", stream: stream, readyPromise: undefined,
      closedPromise: undefined };
    slots.set(writer, record);
    streamRecord.writer = writer;
    const state = streamRecord.state;
    if (state === "writable") {
      if (!writableStreamCloseQueuedOrInFlight(stream) && streamRecord.backpressure) record.readyPromise = deferred();
      else record.readyPromise = deferredResolved(undefined);
      record.closedPromise = deferred();
    } else if (state === "erroring") {
      record.readyPromise = deferredRejected(streamRecord.storedError);
      record.closedPromise = deferred();
    } else if (state === "closed") {
      record.readyPromise = deferredResolved(undefined);
      record.closedPromise = deferredResolved(undefined);
    } else {
      record.readyPromise = deferredRejected(streamRecord.storedError);
      record.closedPromise = deferredRejected(streamRecord.storedError);
    }
  }
  function acquireWritableStreamDefaultWriter(stream) {
    const writer = Object.create(WritableStreamDefaultWriter.prototype);
    setUpWritableStreamDefaultWriter(writer, stream);
    return writer;
  }
  function writableStreamDefaultWriterCloseWithErrorPropagation(writer) {
    const stream = slots.get(writer).stream;
    const record = slots.get(stream);
    if (writableStreamCloseQueuedOrInFlight(stream) || record.state === "closed") return resolved(undefined);
    if (record.state === "errored") return rejected(record.storedError);
    return writableStreamClose(stream);
  }
  function writableStreamDefaultWriterEnsureClosedPromiseRejected(writer, error) {
    const record = slots.get(writer);
    if (record.closedPromise.state === "pending") record.closedPromise.reject(error);
    else record.closedPromise = deferredRejected(error);
    markHandled(record.closedPromise.promise);
  }
  function writableStreamDefaultWriterEnsureReadyPromiseRejected(writer, error) {
    const record = slots.get(writer);
    if (record.readyPromise.state === "pending") record.readyPromise.reject(error);
    else record.readyPromise = deferredRejected(error);
    markHandled(record.readyPromise.promise);
  }
  function writableStreamDefaultWriterGetDesiredSize(writer) {
    const stream = slots.get(writer).stream;
    const state = slots.get(stream).state;
    if (state === "errored" || state === "erroring") return null;
    if (state === "closed") return 0;
    return writableStreamDefaultControllerGetDesiredSize(slots.get(stream).controller);
  }
  function writableStreamDefaultWriterRelease(writer) {
    const record = slots.get(writer);
    const releasedError = new TypeError("The writer was released.");
    writableStreamDefaultWriterEnsureReadyPromiseRejected(writer, releasedError);
    writableStreamDefaultWriterEnsureClosedPromiseRejected(writer, releasedError);
    slots.get(record.stream).writer = undefined;
    record.stream = undefined;
  }
  function writableStreamDefaultWriterWrite(writer, chunk) {
    const stream = slots.get(writer).stream;
    const controller = slots.get(stream).controller;
    const chunkSize = writableStreamDefaultControllerGetChunkSize(controller, chunk);
    if (stream !== slots.get(writer).stream) return rejected(new TypeError("The writer was released."));
    const record = slots.get(stream);
    const state = record.state;
    if (state === "errored") return rejected(record.storedError);
    if (writableStreamCloseQueuedOrInFlight(stream) || state === "closed")
      return rejected(new TypeError("The stream is closing or closed."));
    if (state === "erroring") return rejected(record.storedError);
    const promise = writableStreamAddWriteRequest(stream);
    writableStreamDefaultControllerWrite(controller, chunk, chunkSize);
    return promise;
  }

  // ---- WritableStreamDefaultController ----

  class WritableStreamDefaultController {
    constructor() { internal.illegal(); }
    get signal() { return slotsOf(this, "WritableStreamDefaultController").abortController.signal; }
    error(e) {
      const record = slotsOf(this, "WritableStreamDefaultController");
      if (slots.get(record.stream).state !== "writable") return;
      writableStreamDefaultControllerError(this, e);
    }
  }
  internal.finishInterface(WritableStreamDefaultController, "WritableStreamDefaultController");

  function setUpWritableStreamDefaultController(stream, controller, startAlgorithm, writeAlgorithm, closeAlgorithm,
    abortAlgorithm, highWaterMark, sizeAlgorithm) {
    const record = { kind: "WritableStreamDefaultController", stream: stream, queue: [], queueTotalSize: 0,
      abortController: new global.AbortController(), started: false, strategySizeAlgorithm: sizeAlgorithm,
      strategyHWM: highWaterMark, writeAlgorithm: writeAlgorithm, closeAlgorithm: closeAlgorithm,
      abortAlgorithm: abortAlgorithm };
    slots.set(controller, record);
    slots.get(stream).controller = controller;
    writableStreamUpdateBackpressure(stream, writableStreamDefaultControllerGetBackpressure(controller));
    const startResult = startAlgorithm();
    uponPromise(resolved(startResult), function () {
      record.started = true;
      writableStreamDefaultControllerAdvanceQueueIfNeeded(controller);
    }, function (reason) {
      record.started = true;
      writableStreamDealWithRejection(stream, reason);
    });
  }
  function createWritableStream(startAlgorithm, writeAlgorithm, closeAlgorithm, abortAlgorithm, highWaterMark,
    sizeAlgorithm) {
    const stream = Object.create(WritableStream.prototype);
    initializeWritableStream(stream);
    const controller = Object.create(WritableStreamDefaultController.prototype);
    setUpWritableStreamDefaultController(stream, controller, startAlgorithm, writeAlgorithm, closeAlgorithm,
      abortAlgorithm, highWaterMark === undefined ? 1 : highWaterMark,
      sizeAlgorithm === undefined ? function () { return 1; } : sizeAlgorithm);
    return stream;
  }
  function writableStreamDefaultControllerAdvanceQueueIfNeeded(controller) {
    const record = slots.get(controller);
    const stream = record.stream;
    if (!record.started) return;
    if (slots.get(stream).inFlightWriteRequest !== undefined) return;
    const state = slots.get(stream).state;
    if (state === "erroring") {
      writableStreamFinishErroring(stream);
      return;
    }
    if (record.queue.length === 0) return;
    const value = streams.peekQueueValue(record);
    if (value === closeSentinel) writableStreamDefaultControllerProcessClose(controller);
    else writableStreamDefaultControllerProcessWrite(controller, value);
  }
  function writableStreamDefaultControllerClearAlgorithms(controller) {
    const record = slots.get(controller);
    record.writeAlgorithm = undefined;
    record.closeAlgorithm = undefined;
    record.abortAlgorithm = undefined;
    record.strategySizeAlgorithm = undefined;
  }
  function writableStreamDefaultControllerClose(controller) {
    streams.enqueueValueWithSize(slots.get(controller), closeSentinel, 0);
    writableStreamDefaultControllerAdvanceQueueIfNeeded(controller);
  }
  function writableStreamDefaultControllerGetChunkSize(controller, chunk) {
    const record = slots.get(controller);
    if (record.strategySizeAlgorithm === undefined) return 1;
    try {
      return record.strategySizeAlgorithm(chunk);
    } catch (error) {
      writableStreamDefaultControllerErrorIfNeeded(controller, error);
      return 1;
    }
  }
  function writableStreamDefaultControllerGetDesiredSize(controller) {
    const record = slots.get(controller);
    return record.strategyHWM - record.queueTotalSize;
  }
  function writableStreamDefaultControllerWrite(controller, chunk, chunkSize) {
    const record = slots.get(controller);
    try {
      streams.enqueueValueWithSize(record, chunk, chunkSize);
    } catch (error) {
      writableStreamDefaultControllerErrorIfNeeded(controller, error);
      return;
    }
    const stream = record.stream;
    if (!writableStreamCloseQueuedOrInFlight(stream) && slots.get(stream).state === "writable")
      writableStreamUpdateBackpressure(stream, writableStreamDefaultControllerGetBackpressure(controller));
    writableStreamDefaultControllerAdvanceQueueIfNeeded(controller);
  }
  function writableStreamDefaultControllerErrorIfNeeded(controller, error) {
    if (slots.get(slots.get(controller).stream).state === "writable") writableStreamDefaultControllerError(controller, error);
  }
  function writableStreamDefaultControllerProcessClose(controller) {
    const record = slots.get(controller);
    const stream = record.stream;
    const streamRecord = slots.get(stream);
    streamRecord.inFlightCloseRequest = streamRecord.closeRequest;
    streamRecord.closeRequest = undefined;
    streams.dequeueValue(record);
    const sinkClosePromise = record.closeAlgorithm();
    writableStreamDefaultControllerClearAlgorithms(controller);
    uponPromise(sinkClosePromise, function () {
      writableStreamFinishInFlightClose(stream);
    }, function (reason) {
      writableStreamFinishInFlightCloseWithError(stream, reason);
    });
  }
  function writableStreamDefaultControllerProcessWrite(controller, chunk) {
    const record = slots.get(controller);
    const stream = record.stream;
    const streamRecord = slots.get(stream);
    streamRecord.inFlightWriteRequest = streamRecord.writeRequests.shift();
    const sinkWritePromise = record.writeAlgorithm(chunk);
    uponPromise(sinkWritePromise, function () {
      writableStreamFinishInFlightWrite(stream);
      const state = streamRecord.state;
      streams.dequeueValue(record);
      if (!writableStreamCloseQueuedOrInFlight(stream) && state === "writable")
        writableStreamUpdateBackpressure(stream, writableStreamDefaultControllerGetBackpressure(controller));
      writableStreamDefaultControllerAdvanceQueueIfNeeded(controller);
    }, function (reason) {
      if (streamRecord.state === "writable") writableStreamDefaultControllerClearAlgorithms(controller);
      writableStreamFinishInFlightWriteWithError(stream, reason);
    });
  }
  function writableStreamDefaultControllerGetBackpressure(controller) {
    return writableStreamDefaultControllerGetDesiredSize(controller) <= 0;
  }
  function writableStreamDefaultControllerError(controller, error) {
    const stream = slots.get(controller).stream;
    writableStreamDefaultControllerClearAlgorithms(controller);
    writableStreamStartErroring(stream, error);
  }
  Object.assign(streams, {
    createWritableStream: createWritableStream,
    writableStreamAbort: writableStreamAbort,
    writableStreamCloseQueuedOrInFlight: writableStreamCloseQueuedOrInFlight,
    writableStreamDefaultControllerErrorIfNeeded: writableStreamDefaultControllerErrorIfNeeded,
    acquireWritableStreamDefaultWriter: acquireWritableStreamDefaultWriter,
    writableStreamDefaultWriterWrite: writableStreamDefaultWriterWrite,
    writableStreamDefaultWriterRelease: writableStreamDefaultWriterRelease
  });
  internal.isWritableStream = function (value) { return has(value, "WritableStream"); };

  // ---- Piping ----

  function pipeOptions(options, context) {
    const dictionary = streams.dictionaryOf(options, context);
    const preventAbort = Boolean(dictionary.preventAbort);
    const preventCancel = Boolean(dictionary.preventCancel);
    const preventClose = Boolean(dictionary.preventClose);
    const signal = dictionary.signal;
    if (signal !== undefined) {
      let branded = signal instanceof global.AbortSignal;
      try {
        if (branded) void signal.aborted;
      } catch (error) {
        branded = false;
      }
      if (!branded) throw new TypeError(context + ": member signal is not of type AbortSignal.");
    }
    return { preventAbort: preventAbort, preventCancel: preventCancel, preventClose: preventClose, signal: signal };
  }

  function readableStreamPipeTo(source, dest, preventClose, preventAbort, preventCancel, signal) {
    const sourceRecord = slots.get(source);
    const destRecord = slots.get(dest);
    const reader = streams.acquireReadableStreamDefaultReader(source);
    const writer = acquireWritableStreamDefaultWriter(dest);
    sourceRecord.disturbed = true;
    let shuttingDown = false;
    let finished = false;
    let currentWrite = resolved(undefined);
    const promise = newPromise();

    function waitForWritesToFinish() {
      const oldCurrentWrite = currentWrite;
      return thenOf(currentWrite, function () {
        return oldCurrentWrite !== currentWrite ? waitForWritesToFinish() : undefined;
      });
    }
    function destIsWritable() {
      return destRecord.state === "writable" && !writableStreamCloseQueuedOrInFlight(dest);
    }
    function finalize(isError, error) {
      if (finished) return;
      finished = true;
      writableStreamDefaultWriterRelease(writer);
      streams.readableStreamDefaultReaderRelease(reader);
      if (isError) promise.reject(error);
      else promise.resolve(undefined);
    }
    function shutdownWithAnAction(action, originalIsError, originalError) {
      if (shuttingDown) return;
      shuttingDown = true;
      function doTheRest() {
        uponPromise(action(), function () { finalize(originalIsError, originalError); },
          function (newError) { finalize(true, newError); });
      }
      if (destIsWritable()) uponPromise(waitForWritesToFinish(), doTheRest);
      else doTheRest();
    }
    function shutdown(isError, error) {
      if (shuttingDown) return;
      shuttingDown = true;
      if (destIsWritable()) uponPromise(waitForWritesToFinish(), function () { finalize(isError, error); });
      else finalize(isError, error);
    }

    if (signal !== undefined) {
      const abortAlgorithm = function () {
        if (finished) return;
        const error = signal.reason;
        const actions = [];
        if (!preventAbort)
          actions.push(function () {
            return destRecord.state === "writable" ? writableStreamAbort(dest, error) : resolved(undefined);
          });
        if (!preventCancel)
          actions.push(function () {
            return sourceRecord.state === "readable" ? streams.readableStreamCancel(source, error) : resolved(undefined);
          });
        shutdownWithAnAction(function () {
          return Promise.all(actions.map(function (action) { return action(); }));
        }, true, error);
      };
      if (signal.aborted) {
        abortAlgorithm();
        return promise.promise;
      }
      internal.onAbort(signal, abortAlgorithm);
    }

    function pipeStep() {
      if (shuttingDown) return resolved(true);
      return thenOf(slots.get(writer).readyPromise.promise, function () {
        return new Promise(function (resolveRead, rejectRead) {
          streams.readableStreamDefaultReaderRead(reader, {
            // The write waits for a microtask: a chunk enqueued is not
            // written while enqueue runs.
            chunkSteps: function (chunk) {
              queueMicrotask(function () {
                if (slots.get(writer).stream === undefined) {
                  resolveRead(true);
                  return;
                }
                currentWrite = thenOf(writableStreamDefaultWriterWrite(writer, chunk), undefined, function () {});
                resolveRead(false);
              });
            },
            closeSteps: function () { resolveRead(true); },
            errorSteps: rejectRead
          });
        });
      });
    }
    function pipeLoop() {
      return new Promise(function (resolveLoop, rejectLoop) {
        function next(done) {
          if (done) resolveLoop();
          else thenOf(pipeStep(), next, rejectLoop);
        }
        next(false);
      });
    }

    // Errors go forward, closing goes forward, errors go backward,
    // closing goes backward.
    const readerClosed = slots.get(reader).closedPromise.promise;
    const writerClosed = slots.get(writer).closedPromise.promise;
    function sourceErrored(storedError) {
      if (!preventAbort) shutdownWithAnAction(function () { return writableStreamAbort(dest, storedError); }, true,
        storedError);
      else shutdown(true, storedError);
    }
    function destErrored(storedError) {
      if (!preventCancel)
        shutdownWithAnAction(function () { return streams.readableStreamCancel(source, storedError); }, true,
          storedError);
      else shutdown(true, storedError);
    }
    function sourceClosed() {
      if (!preventClose) shutdownWithAnAction(function () { return writableStreamDefaultWriterCloseWithErrorPropagation(writer); });
      else shutdown();
    }
    if (sourceRecord.state === "errored") sourceErrored(sourceRecord.storedError);
    else uponPromise(readerClosed, undefined, sourceErrored);
    if (destRecord.state === "errored") destErrored(destRecord.storedError);
    else uponPromise(writerClosed, undefined, destErrored);
    if (sourceRecord.state === "closed") sourceClosed();
    else uponPromise(readerClosed, sourceClosed);
    if (writableStreamCloseQueuedOrInFlight(dest) || destRecord.state === "closed") {
      const destClosed = new TypeError("The destination closed before everything was piped to it.");
      if (!preventCancel)
        shutdownWithAnAction(function () { return streams.readableStreamCancel(source, destClosed); }, true, destClosed);
      else shutdown(true, destClosed);
    }
    markHandled(pipeLoop());
    return promise.promise;
  }
  streams.readableStreamPipeTo = readableStreamPipeTo;

  const ReadableStream = global.ReadableStream;
  const pipeMethods = {
    pipeThrough(transform, options) {
      const context = "Failed to execute 'pipeThrough' on 'ReadableStream'";
      slotsOf(this, "ReadableStream");
      if (transform === null || (typeof transform !== "object" && typeof transform !== "function"))
        throw new TypeError(context + ": parameter 1 is not an object.");
      const readable = transform.readable;
      if (!has(readable, "ReadableStream")) throw new TypeError(context + ": member readable is not a ReadableStream.");
      const writable = transform.writable;
      if (!has(writable, "WritableStream")) throw new TypeError(context + ": member writable is not a WritableStream.");
      const settings = pipeOptions(options, context);
      if (streams.isReadableStreamLocked(this)) throw new TypeError(context + ": the stream is locked.");
      if (isWritableStreamLocked(writable)) throw new TypeError(context + ": the writable side is locked.");
      const promise = readableStreamPipeTo(this, writable, settings.preventClose, settings.preventAbort,
        settings.preventCancel, settings.signal);
      markHandled(promise);
      return readable;
    },
    pipeTo(destination, options) {
      const context = "Failed to execute 'pipeTo' on 'ReadableStream'";
      if (!has(this, "ReadableStream")) return rejected(new TypeError("Illegal invocation"));
      if (!has(destination, "WritableStream"))
        return rejected(new TypeError(context + ": parameter 1 is not of type 'WritableStream'."));
      let settings;
      try {
        settings = pipeOptions(options, context);
      } catch (error) {
        return rejected(error);
      }
      if (streams.isReadableStreamLocked(this)) return rejected(new TypeError(context + ": the stream is locked."));
      if (isWritableStreamLocked(destination))
        return rejected(new TypeError(context + ": the destination is locked."));
      return readableStreamPipeTo(this, destination, settings.preventClose, settings.preventAbort,
        settings.preventCancel, settings.signal);
    }
  };
  for (const name of ["pipeThrough", "pipeTo"])
    Object.defineProperty(ReadableStream.prototype, name, { value: pipeMethods[name], writable: true,
      enumerable: true, configurable: true });
})
