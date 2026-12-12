// Streams Standard, part three: transform streams - TransformStream and
// TransformStreamDefaultController - over a readable and a writable
// stream made by the abstract operations of 37- and 38-.
(function (natives, global, internal) {
  "use strict";
  const streams = internal.streams;
  const slots = streams.slots, has = streams.has, slotsOf = streams.slotsOf;
  const newPromise = streams.newPromise, resolved = streams.resolved, rejected = streams.rejected;
  const promiseCall = streams.promiseCall, uponPromise = streams.uponPromise, thenOf = streams.thenOf;

  class TransformStream {
    constructor(transformer, writableStrategy, readableStrategy) {
      const context = "Failed to construct 'TransformStream'";
      const source = transformer === undefined ? null : transformer;
      if (transformer === null || (source !== null && typeof source !== "object" && typeof source !== "function"))
        throw new TypeError(context + ": the transformer is not an object.");
      const writableRecord = streams.strategyOf(writableStrategy, context);
      const readableRecord = streams.strategyOf(readableStrategy, context);
      const dictionary = source === null ? {} : source;
      const cancel = streams.memberFunction(dictionary, "cancel", context);
      const flush = streams.memberFunction(dictionary, "flush", context);
      const readableType = dictionary.readableType;
      const start = streams.memberFunction(dictionary, "start", context);
      const transform = streams.memberFunction(dictionary, "transform", context);
      const writableType = dictionary.writableType;
      if (readableType !== undefined) throw new RangeError(context + ": Invalid readableType is specified.");
      if (writableType !== undefined) throw new RangeError(context + ": Invalid writableType is specified.");
      const readableHighWaterMark = streams.extractHighWaterMark(readableRecord, 0);
      const readableSizeAlgorithm = streams.extractSizeAlgorithm(readableRecord);
      const writableHighWaterMark = streams.extractHighWaterMark(writableRecord, 1);
      const writableSizeAlgorithm = streams.extractSizeAlgorithm(writableRecord);
      const startPromise = newPromise();
      initializeTransformStream(this, startPromise.promise, writableHighWaterMark, writableSizeAlgorithm,
        readableHighWaterMark, readableSizeAlgorithm);
      const controller = Object.create(TransformStreamDefaultController.prototype);
      let transformAlgorithm = function (chunk) {
        try {
          transformStreamDefaultControllerEnqueue(controller, chunk);
          return resolved(undefined);
        } catch (error) {
          return rejected(error);
        }
      };
      if (transform !== undefined)
        transformAlgorithm = function (chunk) { return promiseCall(transform, source, [chunk, controller]); };
      setUpTransformStreamDefaultController(this, controller, transformAlgorithm,
        function () { return promiseCall(flush, source, [controller]); },
        function (reason) { return promiseCall(cancel, source, [reason]); });
      if (start !== undefined) startPromise.resolve(streams.reflectApply(start, source, [controller]));
      else startPromise.resolve(undefined);
    }
    get readable() { return slotsOf(this, "TransformStream").readable; }
    get writable() { return slotsOf(this, "TransformStream").writable; }
  }
  internal.finishInterface(TransformStream, "TransformStream");

  function initializeTransformStream(stream, startPromise, writableHighWaterMark, writableSizeAlgorithm,
    readableHighWaterMark, readableSizeAlgorithm) {
    const record = { kind: "TransformStream", backpressure: undefined, backpressureChangePromise: undefined,
      controller: undefined, readable: undefined, writable: undefined };
    slots.set(stream, record);
    function startAlgorithm() { return startPromise; }
    record.writable = streams.createWritableStream(startAlgorithm,
      function (chunk) { return transformStreamDefaultSinkWriteAlgorithm(stream, chunk); },
      function () { return transformStreamDefaultSinkCloseAlgorithm(stream); },
      function (reason) { return transformStreamDefaultSinkAbortAlgorithm(stream, reason); },
      writableHighWaterMark, writableSizeAlgorithm);
    record.readable = streams.createReadableStream(startAlgorithm,
      function () { return transformStreamDefaultSourcePullAlgorithm(stream); },
      function (reason) { return transformStreamDefaultSourceCancelAlgorithm(stream, reason); },
      readableHighWaterMark, readableSizeAlgorithm);
    transformStreamSetBackpressure(stream, true);
  }
  function readableControllerOf(stream) { return slots.get(slots.get(stream).readable).controller; }
  function writableControllerOf(stream) { return slots.get(slots.get(stream).writable).controller; }

  function transformStreamError(stream, error) {
    streams.readableStreamDefaultControllerError(readableControllerOf(stream), error);
    transformStreamErrorWritableAndUnblockWrite(stream, error);
  }
  function transformStreamErrorWritableAndUnblockWrite(stream, error) {
    transformStreamDefaultControllerClearAlgorithms(slots.get(stream).controller);
    streams.writableStreamDefaultControllerErrorIfNeeded(writableControllerOf(stream), error);
    transformStreamUnblockWrite(stream);
  }
  function transformStreamUnblockWrite(stream) {
    if (slots.get(stream).backpressure) transformStreamSetBackpressure(stream, false);
  }
  function transformStreamSetBackpressure(stream, backpressure) {
    const record = slots.get(stream);
    if (record.backpressureChangePromise !== undefined) record.backpressureChangePromise.resolve(undefined);
    record.backpressureChangePromise = newPromise();
    record.backpressure = backpressure;
  }

  class TransformStreamDefaultController {
    constructor() { internal.illegal(); }
    get desiredSize() {
      const record = slotsOf(this, "TransformStreamDefaultController");
      return streams.readableStreamDefaultControllerGetDesiredSize(readableControllerOf(record.stream));
    }
    enqueue(chunk) {
      slotsOf(this, "TransformStreamDefaultController");
      transformStreamDefaultControllerEnqueue(this, chunk);
    }
    error(reason) {
      const record = slotsOf(this, "TransformStreamDefaultController");
      transformStreamError(record.stream, reason);
    }
    terminate() {
      slotsOf(this, "TransformStreamDefaultController");
      transformStreamDefaultControllerTerminate(this);
    }
  }
  internal.finishInterface(TransformStreamDefaultController, "TransformStreamDefaultController");

  function setUpTransformStreamDefaultController(stream, controller, transformAlgorithm, flushAlgorithm,
    cancelAlgorithm) {
    slots.set(controller, { kind: "TransformStreamDefaultController", stream: stream,
      transformAlgorithm: transformAlgorithm, flushAlgorithm: flushAlgorithm, cancelAlgorithm: cancelAlgorithm,
      finishPromise: undefined });
    slots.get(stream).controller = controller;
  }
  function transformStreamDefaultControllerClearAlgorithms(controller) {
    const record = slots.get(controller);
    record.transformAlgorithm = undefined;
    record.flushAlgorithm = undefined;
    record.cancelAlgorithm = undefined;
  }
  function transformStreamDefaultControllerEnqueue(controller, chunk) {
    const stream = slots.get(controller).stream;
    const readableController = readableControllerOf(stream);
    if (!streams.readableStreamDefaultControllerCanCloseOrEnqueue(readableController))
      throw new TypeError("The readable side cannot take more chunks.");
    try {
      streams.readableStreamDefaultControllerEnqueue(readableController, chunk);
    } catch (error) {
      transformStreamErrorWritableAndUnblockWrite(stream, error);
      throw slots.get(slots.get(stream).readable).storedError;
    }
    const backpressure = streams.readableStreamDefaultControllerHasBackpressure(readableController);
    if (backpressure !== slots.get(stream).backpressure) transformStreamSetBackpressure(stream, true);
  }
  function transformStreamDefaultControllerPerformTransform(controller, chunk) {
    const record = slots.get(controller);
    return thenOf(record.transformAlgorithm(chunk), undefined, function (reason) {
      transformStreamError(record.stream, reason);
      throw reason;
    });
  }
  function transformStreamDefaultControllerTerminate(controller) {
    const stream = slots.get(controller).stream;
    streams.readableStreamDefaultControllerClose(readableControllerOf(stream));
    transformStreamErrorWritableAndUnblockWrite(stream, new TypeError("The transform stream was terminated."));
  }

  function transformStreamDefaultSinkWriteAlgorithm(stream, chunk) {
    const record = slots.get(stream);
    const controller = record.controller;
    if (record.backpressure) {
      return thenOf(record.backpressureChangePromise.promise, function () {
        const writableRecord = slots.get(record.writable);
        if (writableRecord.state === "erroring") throw writableRecord.storedError;
        return transformStreamDefaultControllerPerformTransform(controller, chunk);
      });
    }
    return transformStreamDefaultControllerPerformTransform(controller, chunk);
  }
  // Abort, close and cancel each finish once: the first to come decides.
  function finishOnce(stream, run, onFulfilled, onRejected) {
    const controllerRecord = slots.get(slots.get(stream).controller);
    if (controllerRecord.finishPromise !== undefined) return controllerRecord.finishPromise.promise;
    const finishPromise = newPromise();
    controllerRecord.finishPromise = finishPromise;
    const result = run(controllerRecord);
    transformStreamDefaultControllerClearAlgorithms(slots.get(stream).controller);
    uponPromise(result, function () { onFulfilled(finishPromise); }, function (reason) {
      onRejected(finishPromise, reason);
    });
    return finishPromise.promise;
  }
  function transformStreamDefaultSinkAbortAlgorithm(stream, reason) {
    const readable = slots.get(stream).readable;
    return finishOnce(stream, function (record) { return record.cancelAlgorithm(reason); }, function (finish) {
      const readableRecord = slots.get(readable);
      if (readableRecord.state === "errored") finish.reject(readableRecord.storedError);
      else {
        streams.readableStreamDefaultControllerError(readableRecord.controller, reason);
        finish.resolve(undefined);
      }
    }, function (finish, error) {
      streams.readableStreamDefaultControllerError(slots.get(readable).controller, error);
      finish.reject(error);
    });
  }
  function transformStreamDefaultSinkCloseAlgorithm(stream) {
    const readable = slots.get(stream).readable;
    return finishOnce(stream, function (record) { return record.flushAlgorithm(); }, function (finish) {
      const readableRecord = slots.get(readable);
      if (readableRecord.state === "errored") finish.reject(readableRecord.storedError);
      else {
        streams.readableStreamDefaultControllerClose(readableRecord.controller);
        finish.resolve(undefined);
      }
    }, function (finish, error) {
      streams.readableStreamDefaultControllerError(slots.get(readable).controller, error);
      finish.reject(error);
    });
  }
  function transformStreamDefaultSourceCancelAlgorithm(stream, reason) {
    const writable = slots.get(stream).writable;
    return finishOnce(stream, function (record) { return record.cancelAlgorithm(reason); }, function (finish) {
      const writableRecord = slots.get(writable);
      if (writableRecord.state === "errored") finish.reject(writableRecord.storedError);
      else {
        streams.writableStreamDefaultControllerErrorIfNeeded(writableRecord.controller, reason);
        transformStreamUnblockWrite(stream);
        finish.resolve(undefined);
      }
    }, function (finish, error) {
      streams.writableStreamDefaultControllerErrorIfNeeded(slots.get(writable).controller, error);
      transformStreamUnblockWrite(stream);
      finish.reject(error);
    });
  }
  function transformStreamDefaultSourcePullAlgorithm(stream) {
    transformStreamSetBackpressure(stream, false);
    return slots.get(stream).backpressureChangePromise.promise;
  }
  void has;
})
