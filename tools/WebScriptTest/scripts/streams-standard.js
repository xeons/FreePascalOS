// Streams Standard: byte streams and BYOB readers, writable streams with
// backpressure, transform streams, piping.
var results = {};

// A byte stream read through a BYOB reader into the caller's buffer.
var byteStream = new ReadableStream({
  type: "bytes",
  pull: function (controller) {
    var request = controller.byobRequest;
    request.view[0] = 7;
    request.view[1] = 9;
    request.respond(2);
    controller.close();
  }
});
var byobReader = byteStream.getReader({ mode: "byob" });
check("a byte stream gets a BYOB reader", byobReader instanceof ReadableStreamBYOBReader);
var buffer = new ArrayBuffer(4);
byobReader.read(new Uint8Array(buffer)).then(function (result) {
  results.byob = result.value.length + ":" + result.value[0] + "," + result.value[1] + ":" + buffer.byteLength;
});

// enqueue on a byte stream, read by a default reader.
var enqueued = new ReadableStream({ type: "bytes", start: function (controller) {
  controller.enqueue(new Uint8Array([1, 2, 3]));
  controller.close();
} });
enqueued.getReader().read().then(function (result) {
  results.byteDefault = Object.prototype.toString.call(result.value) + ":" + result.value.length;
});
var thrown = "";
try {
  new ReadableStream().getReader({ mode: "byob" });
} catch (error) {
  thrown = error.name;
}
check("a default stream has no BYOB reader", thrown === "TypeError");

// A writable stream: writes in order, backpressure from the strategy.
var written = [];
var writable = new WritableStream({
  write: function (chunk) { written.push(chunk); }
}, new CountQueuingStrategy({ highWaterMark: 2 }));
var writer = writable.getWriter();
check("the writer's desired size is the high water mark", writer.desiredSize === 2);
writer.write("a");
writer.write("b");
check("queued writes lower the desired size", writer.desiredSize === 0);
writer.close().then(function () { results.writes = written.join(""); });

// An erroring sink rejects the writer's promises.
var failing = new WritableStream({ write: function () { throw new Error("sink"); } });
var failingWriter = failing.getWriter();
failingWriter.write(1).catch(function (error) { results.writeError = error.message; });
failingWriter.closed.catch(function (error) { results.closedError = error.message; });

// The controller's signal aborts with the stream.
var signalled = null;
var aborting = new WritableStream({ start: function (controller) { signalled = controller.signal; } });
aborting.abort("stop");

// Transform and pipe: upper-casing text through pipeThrough into a sink.
var collected = [];
var source = new ReadableStream({ start: function (controller) {
  controller.enqueue("x");
  controller.enqueue("y");
  controller.close();
} });
var upper = new TransformStream({ transform: function (chunk, controller) { controller.enqueue(chunk.toUpperCase()); } });
source.pipeThrough(upper).pipeTo(new WritableStream({ write: function (chunk) { collected.push(chunk); } }))
  .then(function () { results.piped = collected.join(""); });

// terminate() closes the readable side and errors the writable side.
var terminated = new TransformStream({ start: function (controller) { controller.terminate(); } });
terminated.readable.getReader().read().then(function (result) { results.terminatedRead = result.done; });
terminated.writable.getWriter().closed.catch(function (error) { results.terminatedWrite = error.name; });

// An abort signal stops a pipe.
var controllerForPipe = new AbortController();
var endless = new ReadableStream({ pull: function (controller) { controller.enqueue(1); } });
endless.pipeTo(new WritableStream(), { signal: controllerForPipe.signal }).catch(function (error) {
  results.pipeAbort = error.name;
});
controllerForPipe.abort();

// tee on a byte stream clones the chunks.
var teeSource = new ReadableStream({ type: "bytes", start: function (controller) {
  controller.enqueue(new Uint8Array([5]));
  controller.close();
} });
var branches = teeSource.tee();
Promise.all([branches[0].getReader().read(), branches[1].getReader().read()]).then(function (reads) {
  results.tee = reads[0].value[0] + "," + reads[1].value[0] + ":" + (reads[0].value.buffer !== reads[1].value.buffer);
});

function after() {
  check("a BYOB read fills the caller's buffer, which is transferred", results.byob === "2:7,9:0");
  check("a byte stream's default reader gets Uint8Arrays", results.byteDefault === "[object Uint8Array]:3");
  check("writes reach the sink in order", results.writes === "ab");
  check("a failing sink rejects the write and closed", results.writeError === "sink" && results.closedError === "sink");
  check("the controller's signal aborts", signalled !== null && signalled.aborted && signalled.reason === "stop");
  check("pipeThrough and pipeTo carry the chunks", results.piped === "XY");
  check("terminate closes the readable and errors the writable", results.terminatedRead === true &&
    results.terminatedWrite === "TypeError");
  check("an abort signal stops a pipe", results.pipeAbort === "AbortError");
  check("tee clones a byte stream's chunks", results.tee === "5,5:true");
}
